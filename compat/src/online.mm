// GTA Online sandbox (2026-10-29, the user's last todo): what the launcher's GTA Online page, the character creator,
// the trainer's Online page and the game (batch 99) share. No UI here.
// - the launch mode: story (the default), or the sandbox (no story, the player's Online character, the trainer), alone,
//   hosting a session or joining one. The launcher sets it before the game starts; on the Mac, MACPORT_ONLINE does too
//   (=sandbox | host | join:<invite>);
// - the profile the game signs in with in sandbox sessions: the port has no Social Club, so a random 64-bit id kept in
//   Documents/Rockstar Games/GTA V/Online/profile.json and the character's name (rlpresence.cpp, batch 99), and since
//   batch 103 the session code players elsewhere join this player's sessions with (p2p.cpp).
#import <Foundation/Foundation.h>
#include <CommonCrypto/CommonHMAC.h>
#include <os/lock.h>
#include <stdlib.h>
#include <string.h>
#include <string>
#include <vector>
#include <ctype.h>
#include <macport/macport_online.h>
#include "online.h"
#include "p2p.h"
#include "creator_apparel.h"
#include <algorithm>

#define COMPAT_EXPORT extern "C" __attribute__((visibility("default")))

static os_unfair_lock s_onlineLock = OS_UNFAIR_LOCK_INIT;

static NSString *OnlineDir()
{
	return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/Rockstar Games/GTA V/Online"];
}

static std::string SessionValue(const std::string &info, const char *key);	// below

// ---- names (2026-11-07) ----
// A Chinese community server's operator: "player IDs often fail to show up in-game ... My VPS relay can log all player IDs
// correctly, yet the IDs do not render inside the game session". The game keeps 16 bytes of a player's name (rlGamerInfo,
// RL_MAX_NAME_BUF_SIZE 17) and was handed the name cut by bytes: a Chinese name of 6 characters or more (3 bytes each)
// ended in part of a character. Text made from that is nothing on iOS (NSString: nil), so the trainers' player lists had
// empty rows, and the community server, which got 31 bytes from p2p.cpp, logged a longer name than anyone saw in the game:
// an operator's kick by the name players reported found no one. A name cut at 31 bytes also made the profile's and the
// character's files fail to save (nil in a dictionary). Now every copy is cut on a whole character, and the game, p2p.cpp
// (the server) and the trainers all have the same 16 bytes.
static size_t Utf8Length(unsigned char lead)
{
	return lead < 0x80 ? 1 : (lead >> 5) == 6 ? 2 : (lead >> 4) == 14 ? 3 : (lead >> 3) == 30 ? 4 : 0;
}
// the longest start of s made of whole characters and at most maxBytes long
size_t online_utf8_fit(const char *s, size_t maxBytes)
{
	size_t n = 0;
	while (s[n])
	{
		const size_t len = Utf8Length((unsigned char)s[n]);
		size_t i = 1;
		while (len && i < len && ((unsigned char)s[n + i] & 0xC0) == 0x80)	// stops at the terminating 0 too
			i++;
		if (!len || i < len || n + len > maxBytes)
			break;
		n += len;
	}
	return n;
}
// s without broken sequences (a name an older game cut by bytes: its last character's first bytes)
std::string online_utf8_clean(const std::string &s)
{
	std::string out;
	for (size_t n = 0; n < s.size();)
	{
		const size_t len = Utf8Length((unsigned char)s[n]);
		size_t i = 1;
		while (len && i < len && n + i < s.size() && ((unsigned char)s[n + i] & 0xC0) == 0x80)
			i++;
		if (!len || i < len)
		{
			n++;
			continue;
		}
		out.append(s, n, len);
		n += len;
	}
	return out;
}
static void CopyName(char *dst, size_t size, const char *src)
{
	const char *from = src ? src : "";
	const size_t n = online_utf8_fit(from, size - 1);
	memcpy(dst, from, n);
	dst[n] = 0;
}
// What the creators let a player type: what others see (the game's 16 bytes: 16 letters, 5 Chinese characters), cut on
// a whole character as the keyboard composed it
NSString *online_fit_name(NSString *text)
{
	__block NSUInteger bytes = 0, end = 0;
	[text enumerateSubstringsInRange:NSMakeRange(0, text.length) options:NSStringEnumerationByComposedCharacterSequences
	                      usingBlock:^(NSString *piece, NSRange range, NSRange, BOOL *stop) {
		const NSUInteger n = [piece lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
		if (bytes + n > kOnlineNameBytes)
		{
			*stop = YES;
			return;
		}
		bytes += n;
		end = NSMaxRange(range);
	}];
	return end == text.length ? text : [text substringToIndex:end];
}

// ---- launch mode ----

enum { MODE_STORY = 0, MODE_SANDBOX = 1, MODE_HOST = 2, MODE_JOIN = 3 };
static int s_mode = -1;			// -1: not decided yet (the environment's, else story)
static std::string s_joinTarget;	// MODE_JOIN: the invite
// batch 159 (the user: "yes lets do it", GTA Online's own scripts): MACPORT_ONLINE=freemode boots as story mode does (the
// game's own transition runs into GTA Online, -StraightIntoFreemode), with the profile signed in as the sandbox's is
static bool s_freemode;
// batch 159 (the user: friends joining the local GTA Online): "freemode-join:<code or invite>" joins a friend's local GTA
// Online session through the p2p layer; plain "freemode" hosts under the player's code as the sandbox's host does
static std::string s_freemodeJoin;

static void DecideModeLocked()
{
	if (s_mode >= 0)
		return;
	s_mode = MODE_STORY;
	const char *env = getenv("MACPORT_ONLINE");
	if (!env || !*env || !strcmp(env, "0"))
		return;
	if (!strcmp(env, "freemode"))	// batch 159: story mode's boot, signed in
	{
		s_freemode = true;
		return;
	}
	if (!strncmp(env, "freemode-join:", 14))	// batch 159: the same, into a friend's session
	{
		s_freemode = true;
		s_freemodeJoin = env + 14;
		return;
	}
	if (!strcmp(env, "host"))
		s_mode = MODE_HOST;
	else if (!strncmp(env, "join", 4))
	{
		s_mode = MODE_JOIN;
		s_joinTarget = env[4] == ':' ? env + 5 : "";
	}
	else
		s_mode = MODE_SANDBOX;
}

// 0 story, 1 sandbox alone, 2 sandbox hosting a session, 3 sandbox joining one (compat_OnlineJoinTarget)
COMPAT_EXPORT int compat_OnlineMode(void)
{
	os_unfair_lock_lock(&s_onlineLock);
	DecideModeLocked();
	int mode = s_mode;
	os_unfair_lock_unlock(&s_onlineLock);
	return mode;
}

// batch 159: GTA Online's own scripts (MACPORT_ONLINE=freemode): the game's mode is story's, the profile signed in
COMPAT_EXPORT int compat_OnlineFreemode(void)
{
	os_unfair_lock_lock(&s_onlineLock);
	DecideModeLocked();
	const bool freemode = s_freemode;
	os_unfair_lock_unlock(&s_onlineLock);
	return freemode;
}

// batch 159: the friend's session a local GTA Online game joins ("" when it hosts its own)
COMPAT_EXPORT const char *compat_OnlineFreemodeJoinTarget(void)
{
	static char s_target[1024];
	os_unfair_lock_lock(&s_onlineLock);
	DecideModeLocked();
	strlcpy(s_target, s_freemode ? s_freemodeJoin.c_str() : "", sizeof(s_target));
	os_unfair_lock_unlock(&s_onlineLock);
	return s_target;
}

// The launcher, before the game starts
COMPAT_EXPORT void compat_SetOnlineMode(int mode, const char *joinTarget)
{
	os_unfair_lock_lock(&s_onlineLock);
	s_mode = mode;
	s_joinTarget = joinTarget ? joinTarget : "";
	s_freemode = false;
	s_freemodeJoin.clear();
	os_unfair_lock_unlock(&s_onlineLock);
}

// batch 159: the launcher's GTA Online (local): story mode's boot into GTA Online's own scripts, hosting (joinTarget
// NULL or "") or joining a friend's session
COMPAT_EXPORT void compat_SetOnlineFreemode(const char *joinTarget)
{
	os_unfair_lock_lock(&s_onlineLock);
	s_mode = MODE_STORY;
	s_joinTarget.clear();
	s_freemode = true;
	s_freemodeJoin = joinTarget ? joinTarget : "";
	os_unfair_lock_unlock(&s_onlineLock);
}

COMPAT_EXPORT const char *compat_OnlineJoinTarget(void)
{
	static char s_target[1024];
	os_unfair_lock_lock(&s_onlineLock);
	DecideModeLocked();
	strlcpy(s_target, s_joinTarget.c_str(), sizeof(s_target));
	os_unfair_lock_unlock(&s_onlineLock);
	return s_target;
}

// ---- profile ----

static unsigned long long s_profileId;
static char s_profileName[32];
static std::string s_sessionCode;	// batch 103: 12 characters, "" until the first hosted session
// 2026-10-31: the player's community server (launcher › Settings › GTA Online; tools/online_server), "" none, and
// whether its hosted sessions are listed there. p2p.cpp has them from here (p2p_set_server, p2p_set_listing).
static std::string s_server;
static bool s_listed;
// 2026-11-01 (the user's list: "password for server sessions"): the password of this player's hosted sessions ("" none),
// kept in profile.json, and the one typed to join a session with (this launch only). A join carries a proof made from it
// (compat_OnlineJoinProof), never the password; the host's game turns a wrong or missing one away (game batch 115).
static std::string s_password;
static std::string s_joinPassword;
// batch 157 (2026-11-19, a tester: "When a host creates a password-protected private session, the session list sometimes
// shows the lobby as unlocked ... Failed to join"): the session the game is in was made by this device (its host from the
// start: the game's info "made=1") or joined ("made=0": a host's game may hand it over later), and the password the
// last join request went with. The password a hosted session asks for follows from those (HostedSessionPassword).
static bool s_sessionMade = true;
static std::string s_joinedPassword;
// 2026-11-12 (a server operator: "an optional join password for servers ... set and changed from the server console"):
// the community server's join password as the player typed it ("" none), kept in profile.json. p2p.cpp signs its
// hellos to the server with it (gtav_online_server.py turns unsigned or wrongly signed ones away); never sent itself.
static std::string s_serverPassword;
// 2026-11-02 (game batch 121, the user: "change name color above the player in online - basic colors of the rainbow"):
// the colour of this player's name over them in a session (ONLINE_NAME_COLOURS: 0 white), kept in profile.json
static int s_nameColour;
// batch 153 (2026-11-13): the kinds of weapons this player's sessions allow when it hosts (ONLINE_WEAPON_* bits), kept in
// profile.json; the ones on now as the game reports them (compat_OnlineWeaponRulesInEffect), and whose
static unsigned s_weaponsAllowed = ONLINE_WEAPONS_ALL, s_weaponsInEffect = ONLINE_WEAPONS_ALL;
static int s_weaponsSource;
// 2026-11-03 (a server operator: "cross-session ban users by stable client IDs"): this device's own secret, kept in
// profile.json and never sent anywhere: p2p.cpp makes the player's id on each community server from it, so every
// server sees another id and other players can't work one out
static unsigned char s_deviceSecret[16];
static bool s_hasDeviceSecret;

static void SaveProfileLocked()
{
	NSMutableDictionary *out = [@{ @"id": [NSString stringWithFormat:@"%016llx", s_profileId],
	                               @"name": @(online_utf8_clean(s_profileName).c_str()) } mutableCopy];	// 2026-11-07: never nil
	if (!s_sessionCode.empty())
		out[@"code"] = @(s_sessionCode.c_str());
	if (!s_server.empty())
		out[@"server"] = @(s_server.c_str());
	if (s_listed)
		out[@"listed"] = @YES;
	if (!s_password.empty())
		out[@"password"] = @(s_password.c_str());
	if (!s_serverPassword.empty())
		out[@"serverPassword"] = @(s_serverPassword.c_str());
	if (s_nameColour)
		out[@"nameColour"] = @(s_nameColour);
	if (s_weaponsAllowed != ONLINE_WEAPONS_ALL)	// batch 153
		out[@"weaponsAllowed"] = @(s_weaponsAllowed);
	if (s_hasDeviceSecret)
	{
		char hex[33];
		for (int i = 0; i < 16; i++)
			snprintf(hex + 2 * i, 3, "%02x", s_deviceSecret[i]);
		out[@"secret"] = @(hex);
	}
	[[NSFileManager defaultManager] createDirectoryAtPath:OnlineDir() withIntermediateDirectories:YES attributes:nil error:nil];
	[[NSJSONSerialization dataWithJSONObject:out options:NSJSONWritingPrettyPrinted error:nil]
		writeToFile:[OnlineDir() stringByAppendingPathComponent:@"profile.json"] atomically:YES];
}

static void LoadProfileLocked()
{
	if (s_profileId)
		return;
	@autoreleasepool {
		NSString *path = [OnlineDir() stringByAppendingPathComponent:@"profile.json"];
		NSDictionary *d = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] ?: [NSData data] options:0 error:nil];
		if ([d isKindOfClass:NSDictionary.class] && [d[@"id"] isKindOfClass:NSString.class])
			s_profileId = strtoull([d[@"id"] UTF8String], NULL, 16);
		if ([d isKindOfClass:NSDictionary.class] && [d[@"name"] isKindOfClass:NSString.class])
			CopyName(s_profileName, sizeof(s_profileName), [d[@"name"] UTF8String]);	// 2026-11-07: a whole character
		if ([d isKindOfClass:NSDictionary.class] && [d[@"code"] isKindOfClass:NSString.class])
			s_sessionCode = p2p_read_target([d[@"code"] UTF8String]);
		if ([d isKindOfClass:NSDictionary.class] && [d[@"server"] isKindOfClass:NSString.class])
			s_server = [d[@"server"] UTF8String];
		if ([d isKindOfClass:NSDictionary.class] && [d[@"listed"] isKindOfClass:NSNumber.class])
			s_listed = [d[@"listed"] boolValue];
		if ([d isKindOfClass:NSDictionary.class] && [d[@"password"] isKindOfClass:NSString.class])
			s_password = [d[@"password"] UTF8String];
		if ([d isKindOfClass:NSDictionary.class] && [d[@"serverPassword"] isKindOfClass:NSString.class])
			s_serverPassword = [d[@"serverPassword"] UTF8String];
		if ([d isKindOfClass:NSDictionary.class] && [d[@"nameColour"] isKindOfClass:NSNumber.class])
			s_nameColour = std::clamp([d[@"nameColour"] intValue], 0, ONLINE_NAME_COLOURS - 1);
		if ([d isKindOfClass:NSDictionary.class] && [d[@"weaponsAllowed"] isKindOfClass:NSNumber.class])	// batch 153
			s_weaponsAllowed = [d[@"weaponsAllowed"] unsignedIntValue] & ONLINE_WEAPONS_ALL;
		if ([d isKindOfClass:NSDictionary.class] && [d[@"secret"] isKindOfClass:NSString.class] && [d[@"secret"] length] == 32)
		{
			const char *hex = [d[@"secret"] UTF8String];
			s_hasDeviceSecret = true;
			for (int i = 0; i < 16 && s_hasDeviceSecret; i++)
			{
				unsigned v;
				s_hasDeviceSecret = sscanf(hex + 2 * i, "%2x", &v) == 1;
				s_deviceSecret[i] = (unsigned char)v;
			}
		}
		const bool made = !s_profileId || !s_hasDeviceSecret;
		if (!s_profileId)
		{
			while (!s_profileId)
				arc4random_buf(&s_profileId, sizeof(s_profileId));
			s_profileId &= 0x7fffffffffffffffull;	// a RockstarId is signed
		}
		if (!s_hasDeviceSecret)	// 2026-11-03
		{
			arc4random_buf(s_deviceSecret, sizeof(s_deviceSecret));
			s_hasDeviceSecret = true;
		}
		if (made)
			SaveProfileLocked();
	}
	// Mac tests run two games side by side: each its own id and name
	if (const char *id = getenv("MACPORT_ONLINE_ID"))
		s_profileId = strtoull(id, NULL, 16);
	if (const char *name = getenv("MACPORT_ONLINE_NAME"))
		CopyName(s_profileName, sizeof(s_profileName), name);
	if (strlen(s_profileName) < 3)	// rlPresence wants 3 characters at least (bytes: a Chinese name of 2 is 6)
		snprintf(s_profileName, sizeof(s_profileName), "Player%04llu", s_profileId % 10000);
	if (const char *server = getenv("MACPORT_ONLINE_SERVER"))	// Mac tests
		s_server = server;
	if (const char *listed = getenv("MACPORT_ONLINE_LISTED"))
		s_listed = atoi(listed) != 0;
	if (const char *password = getenv("MACPORT_ONLINE_PASSWORD"))	// Mac tests: the host's, and the one to join with
		s_password = password;
	if (const char *password = getenv("MACPORT_ONLINE_JOIN_PASSWORD"))
		s_joinPassword = password;
	if (const char *password = getenv("MACPORT_ONLINE_SERVER_PASSWORD"))	// Mac tests (2026-11-12)
		s_serverPassword = password;
	p2p_set_server(s_server);	// its own lock only: fine under this one
	p2p_set_server_password(s_serverPassword);
}

// 2026-11-03: the device's secret for p2p.cpp's ids on community servers (story mode too: the launcher's list asks a
// server). MACPORT_ONLINE_ID (Mac tests: two games on one profile) makes each game's its own.
COMPAT_EXPORT void compat_OnlineDeviceSecret(unsigned char out[16])
{
	os_unfair_lock_lock(&s_onlineLock);
	LoadProfileLocked();
	memcpy(out, s_deviceSecret, 16);
	os_unfair_lock_unlock(&s_onlineLock);
	if (const char *id = getenv("MACPORT_ONLINE_ID"))
	{
		const unsigned long long v = strtoull(id, NULL, 16);
		for (int i = 0; i < 8; i++)
			out[i] ^= (unsigned char)(v >> (8 * i));
	}
}

// The profile the game signs in with (batch 99, rlpresence.cpp): only in the sandbox, so story mode stays signed out
// as before (batch 67's story money relies on it).
COMPAT_EXPORT bool compat_OnlineProfile(unsigned long long *id, char *name, unsigned nameLen)
{
	if (compat_OnlineMode() == MODE_STORY && !compat_OnlineFreemode())	// batch 159: signed in for GTA Online's own scripts
		return false;
	os_unfair_lock_lock(&s_onlineLock);
	LoadProfileLocked();
	if (id)
		*id = s_profileId;
	if (name && nameLen)	// 2026-11-07: the name as the game keeps it, for every caller (p2p.cpp's for the server too)
		CopyName(name, std::min<size_t>(nameLen, kOnlineNameBytes + 1), s_profileName);
	os_unfair_lock_unlock(&s_onlineLock);
	return true;
}

// The session code players elsewhere join this player's sessions with (batch 103): made the first time it's needed,
// then kept, so friends can use the same code next time; a new one when the player wants (the old one stops working).
// MACPORT_ONLINE_CODE (Mac tests) sets it.
std::string online_session_code(bool renew)
{
	if (const char *code = getenv("MACPORT_ONLINE_CODE"))
		if (!renew)
			return p2p_read_target(code);
	os_unfair_lock_lock(&s_onlineLock);
	LoadProfileLocked();
	if (renew || s_sessionCode.size() != 12)
	{
		s_sessionCode = p2p_new_code();
		@autoreleasepool { SaveProfileLocked(); }
	}
	const std::string code = s_sessionCode;
	os_unfair_lock_unlock(&s_onlineLock);
	return code;
}

// The community server (2026-10-31): the launcher's Settings › GTA Online and the trainer set them
std::string online_server()
{
	os_unfair_lock_lock(&s_onlineLock);
	LoadProfileLocked();
	const std::string server = s_server;
	os_unfair_lock_unlock(&s_onlineLock);
	return server;
}
void online_set_server(const std::string &spec)
{
	os_unfair_lock_lock(&s_onlineLock);
	LoadProfileLocked();
	s_server = spec;
	@autoreleasepool { SaveProfileLocked(); }
	p2p_set_server(spec);
	os_unfair_lock_unlock(&s_onlineLock);
}
// 2026-11-12: the community server's join password (launcher › Settings › GTA Online › Server Password)
std::string online_server_password()
{
	os_unfair_lock_lock(&s_onlineLock);
	LoadProfileLocked();
	const std::string password = s_serverPassword;
	os_unfair_lock_unlock(&s_onlineLock);
	return password;
}
void online_set_server_password(const std::string &typed)
{
	size_t a = 0, b = typed.size();	// without the spaces a keyboard adds at the ends (the server drops them too)
	while (a < b && isspace((unsigned char)typed[a])) a++;
	while (b > a && isspace((unsigned char)typed[b - 1])) b--;
	os_unfair_lock_lock(&s_onlineLock);
	LoadProfileLocked();
	s_serverPassword = typed.substr(a, b - a);
	@autoreleasepool { SaveProfileLocked(); }
	p2p_set_server_password(s_serverPassword);	// its own lock only: fine under this one
	os_unfair_lock_unlock(&s_onlineLock);
}
bool online_listed()
{
	os_unfair_lock_lock(&s_onlineLock);
	LoadProfileLocked();
	const bool listed = s_listed;
	os_unfair_lock_unlock(&s_onlineLock);
	return listed;
}
static void PushListing();	// below
static void UpdateAdvert(const std::string &info);	// below (Bonjour)
void online_set_listed(bool on)
{
	os_unfair_lock_lock(&s_onlineLock);
	LoadProfileLocked();
	s_listed = on;
	@autoreleasepool { SaveProfileLocked(); }
	os_unfair_lock_unlock(&s_onlineLock);
	PushListing();
}
// 2026-11-02 (game batch 121): the name's colour; the game sends it to the session's players (macport_jobs.cpp MJM_TAG)
extern "C" __attribute__((visibility("default"))) int compat_OnlineNameColour(void)
{
	os_unfair_lock_lock(&s_onlineLock);
	LoadProfileLocked();
	const int colour = s_nameColour;
	os_unfair_lock_unlock(&s_onlineLock);
	return colour;
}
void online_set_name_colour(int colour)
{
	os_unfair_lock_lock(&s_onlineLock);
	LoadProfileLocked();
	s_nameColour = std::clamp(colour, 0, ONLINE_NAME_COLOURS - 1);
	@autoreleasepool { SaveProfileLocked(); }
	os_unfair_lock_unlock(&s_onlineLock);
}
const char *online_name_colour_name(int colour)
{
	static const char *const kNames[ONLINE_NAME_COLOURS] = { "White", "Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Pink" };
	return kNames[std::clamp(colour, 0, ONLINE_NAME_COLOURS - 1)];
}

// batch 153 (2026-11-13): the session's weapons. The game asks twice a second: in a community server's own session its
// operator's when it set them (*fromServer 1), else this player's (sent to its session's players while it hosts)
extern "C" __attribute__((visibility("default"))) unsigned compat_OnlineWeaponRules(int *fromServer)
{
	bool serversOwn = false;
	p2p_current_session(&serversOwn);	// before s_onlineLock: p2p's lock comes first
	const long long server = serversOwn ? p2p_server_weapons() : -1;
	if (fromServer)
		*fromServer = server >= 0;
	if (server >= 0)
		return (unsigned)server & ONLINE_WEAPONS_ALL;
	os_unfair_lock_lock(&s_onlineLock);
	LoadProfileLocked();
	const unsigned mine = s_weaponsAllowed;
	os_unfair_lock_unlock(&s_onlineLock);
	return mine;
}
// ... and the ones it keeps the player to now, whose (ONLINE_RULES_*), for the trainer
extern "C" __attribute__((visibility("default"))) void compat_OnlineWeaponRulesInEffect(unsigned allowed, int source)
{
	os_unfair_lock_lock(&s_onlineLock);
	s_weaponsInEffect = allowed & ONLINE_WEAPONS_ALL;
	s_weaponsSource = source;
	os_unfair_lock_unlock(&s_onlineLock);
}
unsigned online_weapons_allowed()
{
	os_unfair_lock_lock(&s_onlineLock);
	LoadProfileLocked();
	const unsigned allowed = s_weaponsAllowed;
	os_unfair_lock_unlock(&s_onlineLock);
	return allowed;
}
void online_set_weapons_allowed(unsigned allowed)
{
	os_unfair_lock_lock(&s_onlineLock);
	LoadProfileLocked();
	s_weaponsAllowed = allowed & ONLINE_WEAPONS_ALL;
	@autoreleasepool { SaveProfileLocked(); }
	os_unfair_lock_unlock(&s_onlineLock);
}
unsigned online_weapons_in_effect(int *source)
{
	os_unfair_lock_lock(&s_onlineLock);
	const unsigned allowed = s_weaponsInEffect;
	if (source)
		*source = s_weaponsSource;
	os_unfair_lock_unlock(&s_onlineLock);
	return allowed;
}

// ---- work in free roam (2026-11-01, game batch 115: macport_work.cpp) ----
// The rounds done in each job, Online/work.json ({"rounds": {"<job>": n}}): its rank (5 a rank) and pay; the shift under
// way for the trainer's Work page ("<job>|on|<rounds>|<earned>", "<job>|going|0|0", "" off shift)
static NSMutableDictionary *s_workRounds;
static std::string s_workStatus;
static NSString *WorkPath() { return [OnlineDir() stringByAppendingPathComponent:@"work.json"]; }
static NSMutableDictionary *WorkRoundsLocked()
{
	if (!s_workRounds)
	{
		NSDictionary *d = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:WorkPath()] ?: [NSData data] options:0 error:nil];
		s_workRounds = [NSMutableDictionary dictionary];
		if ([d isKindOfClass:NSDictionary.class] && [d[@"rounds"] isKindOfClass:NSDictionary.class])
			for (id k in d[@"rounds"])
				if ([k isKindOfClass:NSString.class] && [d[@"rounds"][k] isKindOfClass:NSNumber.class]) s_workRounds[k] = d[@"rounds"][k];
	}
	return s_workRounds;
}
COMPAT_EXPORT int compat_OnlineWorkRounds(const char *job)
{
	if (!job) return 0;
	@autoreleasepool {
		os_unfair_lock_lock(&s_onlineLock);
		const int n = [WorkRoundsLocked()[@(job)] intValue];
		os_unfair_lock_unlock(&s_onlineLock);
		return n;
	}
}
COMPAT_EXPORT void compat_OnlineWorkAddRound(const char *job)
{
	if (!job) return;
	@autoreleasepool {
		os_unfair_lock_lock(&s_onlineLock);
		NSMutableDictionary *r = WorkRoundsLocked();
		r[@(job)] = @([r[@(job)] intValue] + 1);
		[[NSFileManager defaultManager] createDirectoryAtPath:OnlineDir() withIntermediateDirectories:YES attributes:nil error:nil];
		[[NSJSONSerialization dataWithJSONObject:@{ @"rounds": r } options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil]
			writeToFile:WorkPath() atomically:YES];
		os_unfair_lock_unlock(&s_onlineLock);
	}
}
COMPAT_EXPORT void compat_OnlineSetWorkStatus(const char *status)
{
	os_unfair_lock_lock(&s_onlineLock);
	s_workStatus = status ? status : "";
	os_unfair_lock_unlock(&s_onlineLock);
}
std::string online_work_status()
{
	os_unfair_lock_lock(&s_onlineLock);
	const std::string s = s_workStatus;
	os_unfair_lock_unlock(&s_onlineLock);
	return s;
}

// ---- the chat bar (2026-11-01, game batch 115) ----
// What the player typed on a touch screen (the pause menu's Chat, the trainer's GTA Online page) for the game to send as
// its chat box sends a typed message. Nothing writes it anywhere: the queue holds it until the game takes it.
static std::vector<std::string> s_chatOut;
COMPAT_EXPORT void compat_OnlineSendChat(const char *text)
{
	std::string t = text ? text : "";
	while (!t.empty() && isspace((unsigned char)t.back())) t.pop_back();
	size_t a = 0;
	while (a < t.size() && isspace((unsigned char)t[a])) a++;
	t = t.substr(a);
	if (t.empty())
		return;
	if (t.size() > 420)	// the game's box takes 140 characters
		t.resize(420);
	while (!t.empty() && ((unsigned char)t.back() & 0xC0) == 0x80) t.pop_back();	// no half character at the cut
	while (!t.empty() && ((unsigned char)t.back() & 0xC0) == 0xC0) t.pop_back();
	os_unfair_lock_lock(&s_onlineLock);
	if (s_chatOut.size() < 8)
		s_chatOut.push_back(t);
	os_unfair_lock_unlock(&s_onlineLock);
}
COMPAT_EXPORT int compat_OnlineTakeChat(char *out, int size)
{
	if (!out || size <= 0)
		return 0;
	os_unfair_lock_lock(&s_onlineLock);
	const bool any = !s_chatOut.empty();
	if (any)
	{
		strlcpy(out, s_chatOut.front().c_str(), (size_t)size);
		std::fill(s_chatOut.front().begin(), s_chatOut.front().end(), 0);
		s_chatOut.erase(s_chatOut.begin());
	}
	os_unfair_lock_unlock(&s_onlineLock);
	return any ? 1 : 0;
}
bool online_in_session()
{
	std::string state;
	online_session_parse(&state, NULL, NULL);
	return state == "session";
}

// ---- session passwords (2026-11-01) ----

// What a player typed, without the spaces a keyboard adds around it (case counts)
static std::string PasswordFrom(const std::string &typed)
{
	size_t a = 0, b = typed.size();
	while (a < b && isspace((unsigned char)typed[a])) a++;
	while (b > a && isspace((unsigned char)typed[b - 1])) b--;
	return typed.substr(a, b - a);
}
// game batch 170 (2026-11-23, the user: "fix the character name, because after editing the character it's done... character
// name is still player"): GTA Online's own creator names the character (its CHAR_NAME stat), but the name the game shows and
// sends (GET_PLAYER_NAME, the pause menu, the session's players) is this profile's, "Player1234" until a sandbox creator
// named it. The character's name becomes the profile's (game macport_online.cpp MacportCharNameWritten), and the trainers'
// Name row sets both. 0 = not a name (under 3 bytes once trimmed: rlPresence's least), 1 = the same already, 2 = changed;
// the game re-reads it when the count below moves. MACPORT_ONLINE_NAME (Mac tests: two games side by side) keeps its own.
static unsigned s_nameGeneration;
COMPAT_EXPORT int compat_OnlineSetName(const char *name)
{
	char clean[kOnlineNameBytes + 1];
	CopyName(clean, sizeof(clean), PasswordFrom(online_utf8_clean(name ? name : "")).c_str());	// whole characters, as others see it
	if (strlen(clean) < 3)
		return 0;
	os_unfair_lock_lock(&s_onlineLock);
	LoadProfileLocked();
	const bool changed = strcmp(s_profileName, clean) != 0 && !getenv("MACPORT_ONLINE_NAME");
	if (changed)
	{
		CopyName(s_profileName, sizeof(s_profileName), clean);
		@autoreleasepool { SaveProfileLocked(); }
		s_nameGeneration++;
	}
	os_unfair_lock_unlock(&s_onlineLock);
	if (changed)
	{
		fprintf(stderr, "[online] the profile's name is \"%s\" now\n", clean);
		PushListing();	// a community server's list shows the host's name
	}
	return changed ? 2 : 1;
}
COMPAT_EXPORT unsigned compat_OnlineNameGeneration(void)
{
	os_unfair_lock_lock(&s_onlineLock);
	const unsigned generation = s_nameGeneration;
	os_unfair_lock_unlock(&s_onlineLock);
	return generation;
}
std::string online_profile_name()
{
	os_unfair_lock_lock(&s_onlineLock);
	LoadProfileLocked();
	const std::string name = s_profileName;
	os_unfair_lock_unlock(&s_onlineLock);
	return name;
}
std::string online_password()
{
	os_unfair_lock_lock(&s_onlineLock);
	LoadProfileLocked();
	const std::string password = s_password;
	os_unfair_lock_unlock(&s_onlineLock);
	return password;
}
void online_set_password(const std::string &password)
{
	os_unfair_lock_lock(&s_onlineLock);
	LoadProfileLocked();
	s_password = PasswordFrom(password);
	@autoreleasepool { SaveProfileLocked(); }
	os_unfair_lock_unlock(&s_onlineLock);
	PushListing();	// "Password needed" in a server's list
	UpdateAdvert(online_session_info());	// ... and in the nearby one
}
void online_set_join_password(const std::string &password)
{
	os_unfair_lock_lock(&s_onlineLock);
	s_joinPassword = PasswordFrom(password);
	os_unfair_lock_unlock(&s_onlineLock);
}
bool online_joined_with_password()
{
	os_unfair_lock_lock(&s_onlineLock);
	const bool any = !s_joinedPassword.empty();
	os_unfair_lock_unlock(&s_onlineLock);
	return any;
}
// The proof: HMAC-SHA256 keyed with the password over "gtavmp-join", the session's token and the joiner's gamer id
// (both little-endian), its first 16 bytes; 0 (and zeros) without a password
static int PasswordProof(const std::string &password, unsigned long long token, unsigned long long gamerId, unsigned char *out16)
{
	memset(out16, 0, 16);
	if (password.empty())
		return 0;
	unsigned char msg[11 + 16], mac[CC_SHA256_DIGEST_LENGTH];
	memcpy(msg, "gtavmp-join", 11);
	for (int i = 0; i < 8; i++)
	{
		msg[11 + i] = (unsigned char)(token >> (8 * i));
		msg[19 + i] = (unsigned char)(gamerId >> (8 * i));
	}
	CCHmac(kCCHmacAlgSHA256, password.data(), password.size(), msg, sizeof(msg), mac);
	memcpy(out16, mac, 16);
	return 1;
}
COMPAT_EXPORT int compat_OnlineJoinProof(unsigned long long token, unsigned long long gamerId, unsigned char *out16)
{
	os_unfair_lock_lock(&s_onlineLock);
	const std::string password = s_joinPassword;
	s_joinedPassword = password;	// batch 157: what this session's players joined with, if the game hands it to this device
	os_unfair_lock_unlock(&s_onlineLock);
	return PasswordProof(password, token, gamerId, out16);
}
// 2026-11-12 (batch 153, a server operator: "When a player who previously created a password-protected private lobby
// becomes the host of this public session, their private lobby password setting is carried over to the public
// session"): the password a host asks joiners for is its session's, not its player's. The player's own (s_password,
// profile.json) guards only the session this device opened under its own code. The community server's own session
// has none. A session this device joined and then got from its host (the game hands a session over when its host
// leaves) keeps the password its players joined with: the one typed to join it ("" for an open session).
// Batch 157 (2026-11-19, the same tester: "It also occurs in private lobbies now"): this used to tell the device's own
// session from a handed-over one by p2p's code and, without one, by the launcher's mode. A player who started by joining
// (the public session, a friend's) and then opened their own session from the trainer was in neither case: the listing
// was worked out before p2p took the new code, found no code and a joiner's mode, and went out unlocked while the game
// asked for the password (nothing pushed it again until a player came or went). Now the game says which it is.
static std::string HostedSessionPassword()
{
	bool serversOwn = false;
	p2p_current_session(&serversOwn);	// before s_onlineLock: p2p's lock comes first
	os_unfair_lock_lock(&s_onlineLock);
	LoadProfileLocked();
	std::string password;
	if (serversOwn)
		password.clear();
	else if (s_sessionMade)
		password = s_password;	// a session this device opened: its player's
	else
		password = s_joinedPassword;	// one it joined and was handed: the one its players joined with
	os_unfair_lock_unlock(&s_onlineLock);
	return password;
}
COMPAT_EXPORT int compat_OnlineHostProof(unsigned long long token, unsigned long long gamerId, unsigned char *out16)
{
	return PasswordProof(HostedSessionPassword(), token, gamerId, out16);
}

// ---- the character file ----

static NSString *CharacterPath() { return [OnlineDir() stringByAppendingPathComponent:@"character.json"]; }

static NSArray *Floats(const float *v, int n)
{
	NSMutableArray *a = [NSMutableArray array];
	for (int i = 0; i < n; i++)
		[a addObject:@(roundf(v[i] * 1000.0f) / 1000.0f)];
	return a;
}
static NSDictionary *ItemDict(const MacportOnlineItem &it)
{
	return @{ @"dlc": @(it.dlc), @"index": @(it.index), @"texture": @(it.texture), @"palette": @(it.palette) };
}
static void ItemFrom(NSDictionary *d, MacportOnlineItem &it)
{
	if (![d isKindOfClass:NSDictionary.class])
		return;
	it.dlc = (unsigned)[d[@"dlc"] unsignedIntValue];
	it.index = [d[@"index"] intValue];
	it.texture = [d[@"texture"] intValue];
	it.palette = [d[@"palette"] intValue];
}

static NSDictionary *CharacterDict(const MacportOnlineChar *c)
{
	NSMutableArray *overlays = [NSMutableArray array], *comps = [NSMutableArray array], *props = [NSMutableArray array];
	for (int i = 0; i < MPO_OVERLAYS; i++)
		[overlays addObject:@{ @"index": @(c->overlays[i].index), @"opacity": @(roundf(c->overlays[i].opacity * 1000.0f) / 1000.0f),
		                       @"colour": @(c->overlays[i].colour), @"colour2": @(c->overlays[i].colour2) }];
	for (int i = 0; i < MPO_COMPONENTS; i++)
		[comps addObject:ItemDict(c->comps[i])];
	for (int i = 0; i < MPO_PROPS; i++)
		[props addObject:ItemDict(c->props[i])];
	return @{ @"version": @1, @"name": @(online_utf8_clean(c->name).c_str()), @"female": @(c->female ? YES : NO),	// 2026-11-07: never nil
	          @"mother": @(c->mother), @"father": @(c->father), @"resemblance": @(c->resemblance), @"skinTone": @(c->skinTone),
	          @"features": Floats(c->features, MPO_FEATURES), @"eyeColour": @(c->eyeColour),
	          @"hairColour": @(c->hairColour), @"hairHighlight": @(c->hairHighlight),
	          @"overlays": overlays, @"components": comps, @"props": props,
	          @"position": @[ @(c->x), @(c->y), @(c->z), @(c->heading) ] };
}

static bool CharacterFrom(NSDictionary *d, MacportOnlineChar *c)
{
	if (![d isKindOfClass:NSDictionary.class] || ![d[@"name"] isKindOfClass:NSString.class])
		return false;
	memset(c, 0, sizeof(*c));
	c->valid = 1;
	CopyName(c->name, sizeof(c->name), [d[@"name"] UTF8String]);	// 2026-11-07: a whole character
	c->female = [d[@"female"] boolValue] ? 1 : 0;
	c->mother = [d[@"mother"] intValue];
	c->father = [d[@"father"] intValue];
	c->resemblance = [d[@"resemblance"] floatValue];
	c->skinTone = [d[@"skinTone"] floatValue];
	NSArray *f = d[@"features"];
	for (int i = 0; i < MPO_FEATURES && [f isKindOfClass:NSArray.class] && i < (int)f.count; i++)
		c->features[i] = [f[i] floatValue];
	c->eyeColour = [d[@"eyeColour"] intValue];
	c->hairColour = [d[@"hairColour"] intValue];
	c->hairHighlight = [d[@"hairHighlight"] intValue];
	NSArray *o = d[@"overlays"];
	for (int i = 0; i < MPO_OVERLAYS; i++)
	{
		c->overlays[i].index = 255;
		c->overlays[i].opacity = 1.0f;
		NSDictionary *e = [o isKindOfClass:NSArray.class] && i < (int)o.count ? o[i] : nil;
		if (![e isKindOfClass:NSDictionary.class])
			continue;
		c->overlays[i].index = [e[@"index"] intValue];
		c->overlays[i].opacity = [e[@"opacity"] floatValue];
		c->overlays[i].colour = [e[@"colour"] intValue];
		c->overlays[i].colour2 = [e[@"colour2"] intValue];
	}
	NSArray *comps = d[@"components"], *props = d[@"props"];
	for (int i = 0; i < MPO_COMPONENTS; i++)
		ItemFrom([comps isKindOfClass:NSArray.class] && i < (int)comps.count ? comps[i] : nil, c->comps[i]);
	for (int i = 0; i < MPO_PROPS; i++)
	{
		c->props[i].index = -1;
		ItemFrom([props isKindOfClass:NSArray.class] && i < (int)props.count ? props[i] : nil, c->props[i]);
	}
	NSArray *p = d[@"position"];
	if ([p isKindOfClass:NSArray.class] && p.count == 4)
	{
		c->x = [p[0] floatValue];
		c->y = [p[1] floatValue];
		c->z = [p[2] floatValue];
		c->heading = [p[3] floatValue];
	}
	return true;
}

COMPAT_EXPORT int compat_OnlineLoadCharacter(MacportOnlineChar *out)
{
	@autoreleasepool {
		NSData *data = [NSData dataWithContentsOfFile:CharacterPath()];
		NSDictionary *d = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
		return CharacterFrom(d, out) ? 1 : 0;
	}
}

COMPAT_EXPORT void compat_OnlineSaveCharacter(const MacportOnlineChar *in)
{
	@autoreleasepool {
		[[NSFileManager defaultManager] createDirectoryAtPath:OnlineDir() withIntermediateDirectories:YES attributes:nil error:nil];
		NSData *data = [NSJSONSerialization dataWithJSONObject:CharacterDict(in) options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
		[data writeToFile:CharacterPath() atomically:YES];
		// the profile's name follows the character's (the name others see in sessions)
		os_unfair_lock_lock(&s_onlineLock);
		LoadProfileLocked();
		if (in->name[0] && strcmp(s_profileName, in->name) && !getenv("MACPORT_ONLINE_NAME"))
		{
			CopyName(s_profileName, sizeof(s_profileName), in->name);	// 2026-11-07: a whole character
			SaveProfileLocked();
		}
		os_unfair_lock_unlock(&s_onlineLock);
	}
}

// ---- outfits (2026-11-02, game batch 121) ----
// The user: "online outfit favorite list (save an online character look, so it can be scrolled thru)". Looks saved off
// the character (Online/outfits.json: {"outfits": [{"name", "female", "look", "saved"}]}, oldest first), the game's text
// for each (compat_OnlineSaveOutfit); the trainer's Outfits page wears one ("online outfit wear <look>", the character's
// own look from then on) and steps through the ones for the character's model.

static NSString *OutfitsPath() { return [OnlineDir() stringByAppendingPathComponent:@"outfits.json"]; }
static NSMutableArray<NSDictionary *> *LoadOutfits()
{
	NSData *data = [NSData dataWithContentsOfFile:OutfitsPath()];
	NSDictionary *d = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
	NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
	if ([d isKindOfClass:NSDictionary.class] && [d[@"outfits"] isKindOfClass:NSArray.class])
		for (NSDictionary *o in d[@"outfits"])
			if ([o isKindOfClass:NSDictionary.class] && [o[@"name"] isKindOfClass:NSString.class] && [o[@"look"] isKindOfClass:NSString.class])
				[out addObject:o];
	return out;
}
static void SaveOutfits(NSArray<NSDictionary *> *outfits)
{
	[[NSFileManager defaultManager] createDirectoryAtPath:OnlineDir() withIntermediateDirectories:YES attributes:nil error:nil];
	[[NSJSONSerialization dataWithJSONObject:@{ @"outfits": outfits } options:NSJSONWritingPrettyPrinted error:nil]
		writeToFile:OutfitsPath() atomically:YES];
}
COMPAT_EXPORT void compat_OnlineSaveOutfit(int female, const char *look)
{
	@autoreleasepool {
		NSMutableArray<NSDictionary *> *outfits = LoadOutfits();
		int n = 1;	// "Outfit <n>": one past the highest
		for (NSDictionary *o in outfits)
			if ([o[@"name"] hasPrefix:@"Outfit "])
				n = std::max(n, [[o[@"name"] substringFromIndex:7] intValue] + 1);
		NSDateFormatter *when = [NSDateFormatter new];
		when.dateFormat = @"d MMM, HH:mm";
		[outfits addObject:@{ @"name": [NSString stringWithFormat:@"Outfit %d", n], @"female": @(female != 0), @"look": @(look ?: ""),
		                      @"saved": [when stringFromDate:NSDate.date] }];
		SaveOutfits(outfits);
	}
}
std::vector<OnlineOutfit> online_outfits()
{
	std::vector<OnlineOutfit> out;
	@autoreleasepool {
		for (NSDictionary *o in LoadOutfits())
			out.push_back(OnlineOutfit{ [o[@"name"] UTF8String], [o[@"look"] UTF8String],
			                            [o[@"saved"] isKindOfClass:NSString.class] ? [o[@"saved"] UTF8String] : "", [o[@"female"] boolValue] });
	}
	return out;
}
void online_remove_outfit(size_t index)
{
	@autoreleasepool {
		NSMutableArray<NSDictionary *> *outfits = LoadOutfits();
		if (index >= outfits.count)
			return;
		[outfits removeObjectAtIndex:index];
		SaveOutfits(outfits);
	}
}
bool online_character_female()
{
	MacportOnlineChar c;
	return compat_OnlineLoadCharacter(&c) && c.female;
}

// ---- the weapons file (2026-10-30, game batch 105) ----
// What the character carries, Online/weapons.json, kept by the game every 10 s and given back when the character is in
// the world (macport_armoury.cpp). The game's text (a line each: "selected <hash> <name>", "weapon <hash> <name> <ammo>
// <tint>", "comp <hash> <name> <tint>" after its weapon) is kept by the game's names (WEAPON_PISTOL,
// COMPONENT_PISTOL_CLIP_02; "0x..." for one without), which give the hashes back.

static NSString *WeaponsPath() { return [OnlineDir() stringByAppendingPathComponent:@"weapons.json"]; }

static unsigned NameHash(NSString *name)	// rage's atStringHash, or the "0x..." of a name the game hadn't got
{
	const char *s = name.UTF8String ?: "";
	if (s[0] == '0' && (s[1] == 'x' || s[1] == 'X'))
		return (unsigned)strtoul(s + 2, NULL, 16);
	unsigned h = 0;
	for (; *s; s++)
	{
		unsigned char c = (unsigned char)*s;
		if (c >= 'A' && c <= 'Z') c += 32;
		else if (c == '\\') c = '/';
		h += c;
		h += h << 10;
		h ^= h >> 6;
	}
	h += h << 3;
	h ^= h >> 11;
	return h + (h << 15);
}

COMPAT_EXPORT void compat_OnlineSaveWeapons(const char *loadout)
{
	@autoreleasepool {
		NSMutableArray *weapons = [NSMutableArray array];
		NSString *selected = @"";
		for (NSString *line in [@(loadout ?: "") componentsSeparatedByString:@"\n"])
		{
			NSArray<NSString *> *f = [line componentsSeparatedByString:@"\t"];
			if ([f[0] isEqualToString:@"selected"] && f.count >= 3) selected = f[2];
			else if ([f[0] isEqualToString:@"weapon"] && f.count >= 5)
				[weapons addObject:@{ @"weapon": f[2], @"ammo": @(f[3].intValue), @"tint": @(f[4].intValue), @"components": [NSMutableArray array] }];
			else if ([f[0] isEqualToString:@"comp"] && f.count >= 4 && weapons.count)
				[weapons.lastObject[@"components"] addObject:@{ @"component": f[2], @"tint": @(f[3].intValue) }];
		}
		[[NSFileManager defaultManager] createDirectoryAtPath:OnlineDir() withIntermediateDirectories:YES attributes:nil error:nil];
		NSDictionary *d = @{ @"version": @1, @"selected": selected, @"weapons": weapons };
		NSData *data = [NSJSONSerialization dataWithJSONObject:d options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
		[data writeToFile:WeaponsPath() atomically:YES];
	}
}

// ---- the money file (2026-10-31, game batch 108; the user: "make it so that money stays throughout sessions (just like
// guns do)"): the character's cash, Online/money.json, written by the game when it changes and given back when the
// character is in the world (macport_online.cpp MacportUpdateCash)
static NSString *MoneyPath() { return [OnlineDir() stringByAppendingPathComponent:@"money.json"]; }

COMPAT_EXPORT void compat_OnlineSaveCash(long long cash)
{
	@autoreleasepool {
		[[NSFileManager defaultManager] createDirectoryAtPath:OnlineDir() withIntermediateDirectories:YES attributes:nil error:nil];
		NSData *data = [NSJSONSerialization dataWithJSONObject:@{ @"version": @1, @"cash": @(MAX(cash, 0LL)) }
		                                               options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
		[data writeToFile:MoneyPath() atomically:YES];
	}
}

// The cash the file has, -1 when there's no file (or one this can't read)
COMPAT_EXPORT long long compat_OnlineLoadCash(void)
{
	@autoreleasepool {
		NSData *data = [NSData dataWithContentsOfFile:MoneyPath()];
		NSDictionary *d = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
		if (![d isKindOfClass:NSDictionary.class] || ![d[@"cash"] isKindOfClass:NSNumber.class])
			return -1;
		return MAX([d[@"cash"] longLongValue], 0LL);
	}
}

// The game's text again, "" when there's no file (or one this can't read)
COMPAT_EXPORT const char *compat_OnlineLoadWeapons(void)
{
	static std::string s_text;
	s_text.clear();
	@autoreleasepool {
		NSData *data = [NSData dataWithContentsOfFile:WeaponsPath()];
		NSDictionary *d = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
		if (![d isKindOfClass:NSDictionary.class] || ![d[@"weapons"] isKindOfClass:NSArray.class])
			return "";
		char line[256];
		if ([d[@"selected"] isKindOfClass:NSString.class] && [d[@"selected"] length])
		{
			snprintf(line, sizeof(line), "selected\t%u\t%s\n", NameHash(d[@"selected"]), [d[@"selected"] UTF8String]);
			s_text += line;
		}
		for (NSDictionary *w in d[@"weapons"])
		{
			if (![w isKindOfClass:NSDictionary.class] || ![w[@"weapon"] isKindOfClass:NSString.class])
				continue;
			snprintf(line, sizeof(line), "weapon\t%u\t%s\t%d\t%d\n", NameHash(w[@"weapon"]), [w[@"weapon"] UTF8String], [w[@"ammo"] intValue], [w[@"tint"] intValue]);
			s_text += line;
			if ([w[@"components"] isKindOfClass:NSArray.class])
				for (NSDictionary *c in w[@"components"])
					if ([c isKindOfClass:NSDictionary.class] && [c[@"component"] isKindOfClass:NSString.class])
					{
						snprintf(line, sizeof(line), "comp\t%u\t%s\t%d\n", NameHash(c[@"component"]), [c[@"component"] UTF8String], [c[@"tint"] intValue]);
						s_text += line;
					}
		}
	}
	return s_text.c_str();
}

// ---- the creator ----
// The game opens it (its own thread); the panel (main thread) edits the working copy and says when it's done.

static MacportOnlineChar s_creatorChar;
static bool s_creatorChanged, s_creatorOpen, s_creatorFirst;
static int s_creatorDone, s_creatorView;
static float s_creatorTurn, s_creatorPanel = 0.33f;
static int s_counts[2][MPO_COMPONENTS + MPO_PROPS];
static int s_overlayCounts[MPO_OVERLAYS], s_hairColours = 64, s_makeupColours = 64;
static int s_textures[MPO_COMPONENTS + MPO_PROPS];
static void (*s_creatorOpenHook)(bool firstTime);	// the panel (cheatmenu.mm / cheatmenu_mac.mm) sets it

COMPAT_EXPORT void compat_OnlineSetCounts(int female, const int *drawables, const int *props, const int *overlays, int hairColours, int makeupColours)
{
	if (const char *dump = getenv("MACPORT_CREATOR_DUMP"))	// Mac tests, as compat_OnlineSetApparel's
		if (FILE *f = fopen((std::string(dump) + (female ? ".female" : ".male") + ".counts").c_str(), "w"))
		{
			for (int i = 0; i < MPO_COMPONENTS; i++) fprintf(f, "%d ", drawables[i]);
			for (int i = 0; i < MPO_PROPS; i++) fprintf(f, "%d ", props[i]);
			for (int i = 0; i < MPO_OVERLAYS; i++) fprintf(f, "%d ", overlays[i]);
			fprintf(f, "%d %d\n", hairColours, makeupColours);
			fclose(f);
		}
	os_unfair_lock_lock(&s_onlineLock);
	for (int i = 0; i < MPO_COMPONENTS; i++)
		s_counts[female ? 1 : 0][i] = drawables[i];
	for (int i = 0; i < MPO_PROPS; i++)
		s_counts[female ? 1 : 0][MPO_COMPONENTS + i] = props[i];
	for (int i = 0; i < MPO_OVERLAYS; i++)
		s_overlayCounts[i] = overlays[i];
	s_hairColours = hairColours > 0 ? hairColours : 64;
	s_makeupColours = makeupColours > 0 ? makeupColours : 64;
	os_unfair_lock_unlock(&s_onlineLock);
}

COMPAT_EXPORT void compat_OnlineSetTextures(const int *compTextures, const int *propTextures)
{
	os_unfair_lock_lock(&s_onlineLock);
	for (int i = 0; i < MPO_COMPONENTS; i++)
		s_textures[i] = compTextures[i];
	for (int i = 0; i < MPO_PROPS; i++)
		s_textures[MPO_COMPONENTS + i] = propTextures[i];
	os_unfair_lock_unlock(&s_onlineLock);
}
// The clothes by name (game batch 100): the game's lines, parsed into each slot's list, sorted by drawable then texture
// (base game first, then the packs in the order the game numbered them), an item once
static std::shared_ptr<const CRApparel> s_apparel[2];
COMPAT_EXPORT void compat_OnlineSetApparel(int female, const char *items, unsigned length)
{
	// MACPORT_CREATOR_DUMP=<file> (Mac tests): the list as the game sent it, for tools/creatorharness
	if (const char *dump = getenv("MACPORT_CREATOR_DUMP"))
		if (FILE *f = fopen((std::string(dump) + (female ? ".female" : ".male")).c_str(), "w"))
		{
			fwrite(items, 1, length, f);
			fclose(f);
		}
	auto list = std::make_shared<CRApparel>();
	const char *p = items, *end = items ? items + length : items;
	while (p && p < end)
	{
		const char *eol = (const char *)memchr(p, '\n', (size_t)(end - p));
		if (!eol)
			eol = end;
		const std::string line(p, (size_t)(eol - p));
		p = eol + 1;
		// five fields between tabs (the pack's may be empty: scanf's \t would skip over it)
		std::vector<std::string> f;
		for (size_t at = 0;;)
		{
			const size_t tab = line.find('\t', at);
			f.push_back(line.substr(at, tab == std::string::npos ? std::string::npos : tab - at));
			if (tab == std::string::npos || f.size() == 5)
				break;
			at = tab + 1;
		}
		const int slot = f.size() == 5 ? atoi(f[0].c_str()) : -1;
		if (slot < 0 || slot >= MPO_COMPONENTS + MPO_PROPS || f[4].empty())
			continue;
		list->slots[slot].push_back({ atoi(f[1].c_str()), atoi(f[2].c_str()), f[3], f[4] });
	}
	for (auto &items : list->slots)
	{
		std::stable_sort(items.begin(), items.end(), [](const CRApparelItem &a, const CRApparelItem &b) {
			return a.drawable != b.drawable ? a.drawable < b.drawable : a.texture < b.texture;
		});
		items.erase(std::unique(items.begin(), items.end(), [](const CRApparelItem &a, const CRApparelItem &b) {
			return a.drawable == b.drawable && a.texture == b.texture;
		}), items.end());
	}
	size_t named = 0;
	for (const auto &items : list->slots)
		named += items.size();
	fprintf(stderr, "[online] clothes by name (%s): %zu items, %zu tops, %zu pants, %zu shoes, %zu hats\n", female ? "female" : "male", named,
	        list->slots[11].size(), list->slots[4].size(), list->slots[6].size(), list->slots[MPO_COMPONENTS].size());
	os_unfair_lock_lock(&s_onlineLock);
	s_apparel[female ? 1 : 0] = list;
	os_unfair_lock_unlock(&s_onlineLock);
}
std::shared_ptr<const CRApparel> online_apparel(int female)
{
	os_unfair_lock_lock(&s_onlineLock);
	std::shared_ptr<const CRApparel> list = s_apparel[female ? 1 : 0];
	os_unfair_lock_unlock(&s_onlineLock);
	return list ? list : std::make_shared<const CRApparel>();
}

int online_texture_count(int slot)	// textures of the item worn in slot 0..11 (props 12..20)
{
	os_unfair_lock_lock(&s_onlineLock);
	const int n = s_textures[slot];
	os_unfair_lock_unlock(&s_onlineLock);
	return n;
}
int online_overlay_count(int overlay)
{
	os_unfair_lock_lock(&s_onlineLock);
	const int n = s_overlayCounts[overlay];
	os_unfair_lock_unlock(&s_onlineLock);
	return n;
}
int online_colour_count(bool makeup) { return makeup ? s_makeupColours : s_hairColours; }

COMPAT_EXPORT void compat_OnlineCreatorOpen(const MacportOnlineChar *current, int firstTime)
{
	os_unfair_lock_lock(&s_onlineLock);
	s_creatorChar = *current;
	s_creatorChanged = false;
	s_creatorDone = 0;
	s_creatorView = 0;
	s_creatorTurn = 0.0f;
	s_creatorOpen = true;
	s_creatorFirst = firstTime != 0;
	void (*hook)(bool) = s_creatorOpenHook;
	os_unfair_lock_unlock(&s_onlineLock);
	if (const char *test = getenv("MACPORT_CREATOR_TEST"))	// Mac tests: save at once (the default look and the name)
	{
		if (*test == '1')
		{
			os_unfair_lock_lock(&s_onlineLock);
			s_creatorDone = 1;
			os_unfair_lock_unlock(&s_onlineLock);
			return;
		}
	}
	if (hook)
		dispatch_async(dispatch_get_main_queue(), ^{ hook(firstTime != 0); });
}

COMPAT_EXPORT int compat_OnlineCreatorTake(MacportOnlineChar *out)
{
	os_unfair_lock_lock(&s_onlineLock);
	const bool changed = s_creatorChanged;
	if (changed)
		*out = s_creatorChar;
	s_creatorChanged = false;
	os_unfair_lock_unlock(&s_onlineLock);
	return changed ? 1 : 0;
}

COMPAT_EXPORT int compat_OnlineCreatorDone(void)
{
	os_unfair_lock_lock(&s_onlineLock);
	const int done = s_creatorDone;
	if (done)
		s_creatorOpen = false;
	s_creatorDone = 0;
	os_unfair_lock_unlock(&s_onlineLock);
	return done;
}

COMPAT_EXPORT int compat_OnlineCreatorView(float *turn, float *panel)
{
	os_unfair_lock_lock(&s_onlineLock);
	const int view = s_creatorView;
	if (panel)
		*panel = s_creatorPanel;
	if (turn)
		*turn = s_creatorTurn;
	s_creatorTurn = 0.0f;
	os_unfair_lock_unlock(&s_onlineLock);
	return view;
}

// The panel's side (main thread)
bool online_creator_get(MacportOnlineChar *c, bool *firstTime)
{
	os_unfair_lock_lock(&s_onlineLock);
	const bool open = s_creatorOpen;
	*c = s_creatorChar;
	if (firstTime)
		*firstTime = s_creatorFirst;
	os_unfair_lock_unlock(&s_onlineLock);
	return open;
}
void online_creator_set(const MacportOnlineChar *c)
{
	os_unfair_lock_lock(&s_onlineLock);
	s_creatorChar = *c;
	s_creatorChanged = true;
	os_unfair_lock_unlock(&s_onlineLock);
}
void online_creator_view(int view, float turn)
{
	os_unfair_lock_lock(&s_onlineLock);
	if (view >= 0)
		s_creatorView = view;
	s_creatorTurn += turn;
	os_unfair_lock_unlock(&s_onlineLock);
}
void online_creator_panel(float fraction)
{
	os_unfair_lock_lock(&s_onlineLock);
	s_creatorPanel = fraction;
	os_unfair_lock_unlock(&s_onlineLock);
}
void online_creator_finish(bool save)
{
	os_unfair_lock_lock(&s_onlineLock);
	s_creatorDone = save ? 1 : 2;
	os_unfair_lock_unlock(&s_onlineLock);
}
int online_count(int female, int slot)	// drawables for slot 0..11, props for 12..20
{
	os_unfair_lock_lock(&s_onlineLock);
	const int n = s_counts[female ? 1 : 0][slot];
	os_unfair_lock_unlock(&s_onlineLock);
	return n;
}
void online_set_creator_hook(void (*hook)(bool firstTime))
{
	os_unfair_lock_lock(&s_onlineLock);
	s_creatorOpenHook = hook;
	os_unfair_lock_unlock(&s_onlineLock);
}

// ---- the session: what the game reports, what the trainer's Online page asks for ----

static std::string s_sessionInfo;
static std::string s_commands[8];
static int s_commandCount;

static void UpdateAdvert(const std::string &info);	// below (Bonjour)
COMPAT_EXPORT void compat_OnlineSetSessionInfo(const char *info)
{
	os_unfair_lock_lock(&s_onlineLock);
	s_sessionInfo = info ? info : "";
	const std::string copy = s_sessionInfo;
	s_sessionMade = SessionValue(copy, "made") != "0";	// batch 157 (games before it send none: made)
	os_unfair_lock_unlock(&s_onlineLock);
	// 2026-11-07, Mac tests (MACPORT_TEST_SESSION_INFO=1): the players' lines as the trainer gets them (names, ids)
	static const bool s_traceInfo = getenv("MACPORT_TEST_SESSION_INFO") != NULL;
	if (s_traceInfo)
		for (size_t at = 0; (at = copy.find("player=", at)) != std::string::npos; at++)
			fprintf(stderr, "[online] test: %s\n", copy.substr(at, copy.find('\n', at) - at).c_str());
	// batch 103: a hosted session opens to players elsewhere under the host's code; a member's ends with the game's
	const bool host = SessionValue(copy, "host") == "1", hosting = host && SessionValue(copy, "state") == "session";
	// batch 157: p2p first, then the listing for the code it hosts under now (p2p_set_listing's forCode: the server lists the
	// session from the next hello). The game sends this every 3 s even when nothing changed, so these follow p2p's state.
	p2p_game_session(SessionValue(copy, "state"), host, SessionValue(copy, "invite"), hosting ? online_session_code(false) : "");
	PushListing();	// 2026-10-31: what a community server lists (players, mods, build)
	UpdateAdvert(copy);
}

// 2026-10-31: a hosted session in a community server's list: listed or not (the player's choice), its players, the mods
// signature others compare with theirs (as in the Bonjour advert), the build (MacportBuildDate of a release)
static void PushListing()
{
	std::vector<OnlinePlayer> players;
	online_session_parse(NULL, NULL, &players);
	NSString *build = NSBundle.mainBundle.infoDictionary[@"MacportBuildDate"];
	const std::string code = p2p_current_session(NULL);	// batch 157: the code this listing is for
	p2p_set_listing(online_listed(), std::max<int>(1, (int)players.size()), online_mods_signature(),
	                [build isKindOfClass:NSString.class] ? build.UTF8String : "dev", HostedSessionPassword().empty() ? "" : kOnlineLockedNote, code);	// batch 153
}

std::string online_session_info()
{
	os_unfair_lock_lock(&s_onlineLock);
	std::string s = s_sessionInfo;
	os_unfair_lock_unlock(&s_onlineLock);
	return s;
}

void online_command(const char *command)
{
	os_unfair_lock_lock(&s_onlineLock);
	if (s_commandCount < 8)
		s_commands[s_commandCount++] = command;
	os_unfair_lock_unlock(&s_onlineLock);
}

COMPAT_EXPORT const char *compat_OnlineTakeCommand(void)
{
	static char s_taken[1100];
	os_unfair_lock_lock(&s_onlineLock);
	const bool any = s_commandCount > 0;
	if (any)
	{
		strlcpy(s_taken, s_commands[0].c_str(), sizeof(s_taken));
		for (int i = 1; i < s_commandCount; i++)
			s_commands[i - 1] = s_commands[i];
		s_commandCount--;
	}
	os_unfair_lock_unlock(&s_onlineLock);
	return any ? s_taken : NULL;
}

// ---- invites ----
// Batch 103: a session code ("K7Q2-M9XD-4PWA"), or an invite: "gtavmp:2." + the code + the host's addresses
// (p2p.cpp), either inside a message. Batch 99's (MACPORT_P2P=0, Mac tests): the host's session info
// (rlSessionInfo::ToString: base64, ~124 characters) after "gtavmp:", or a bare long base64 run.

static std::string SessionValue(const std::string &info, const char *key)
{
	const std::string k = std::string(key) + "=";
	size_t at = info.find(k);
	if (at != 0 && at != std::string::npos)
		at = info.find("\n" + k), at = at == std::string::npos ? at : at + 1;
	if (at == std::string::npos)
		return "";
	const size_t end = info.find('\n', at);
	return info.substr(at + k.size(), end == std::string::npos ? std::string::npos : end - at - k.size());
}

std::string online_extract_invite(const char *text)
{
	if (!text)
		return "";
	const std::string target = p2p_read_target(text);
	if (!target.empty())
		return target;
	auto b64 = [](char c) { return isalnum((unsigned char)c) || c == '+' || c == '/' || c == '='; };
	const char *p = strstr(text, "gtavmp:");
	if (p)
	{
		p += 7;
		std::string out;
		while (*p && b64(*p))
			out += *p++;
		return out.size() >= 40 ? out : "";
	}
	// the longest base64 run
	std::string best, run;
	for (const char *q = text;; q++)
	{
		if (*q && b64(*q))
			run += *q;
		else
		{
			if (run.size() > best.size())
				best = run;
			run.clear();
			if (!*q)
				break;
		}
	}
	return best.size() >= 100 ? best : "";
}

// The invite in the session the game is in ("" when none): the hosted session's (batch 103), batch 99's otherwise
std::string online_current_invite()
{
	if (compat_P2pActive() == 1)
		return p2p_invite();
	const std::string invite = SessionValue(online_session_info(), "invite");
	return invite.empty() ? "" : "gtavmp:" + invite;
}

// What a player sends a friend: the code to type, and the invite (the host's addresses: faster, and no DHT needed)
std::string online_invite_message()
{
	const std::string invite = online_current_invite();
	if (invite.empty())
		return "";
	char name[32] = "";
	compat_OnlineProfile(NULL, name, sizeof(name));
	const std::string code = p2p_target_code(invite);
	if (code.empty())
		return std::string("Join ") + name + "'s GTA V sandbox session: open the GTA Online page in the launcher (or the trainer's "
			"Online page), then Join with this copied. " + invite;
	return std::string("Join ") + name + "'s GTA V session, code " + code + ": in the launcher's GTA Online page pick Join, "
		"then Enter Code or Paste Invite with this message copied. " + invite;
}

// The session as lines for the trainer and the launcher: state (alone / connecting / session), host, players
bool online_session_parse(std::string *state, bool *host, std::vector<OnlinePlayer> *players)
{
	const std::string info = online_session_info();
	if (state)
		*state = SessionValue(info, "state");
	if (host)
		*host = SessionValue(info, "host") == "1";
	if (players)
	{
		players->clear();
		size_t at = 0;
		while ((at = info.find("player=", at)) != std::string::npos)
		{
			at += 7;
			const size_t end = info.find('\n', at);
			const std::string line = info.substr(at, end == std::string::npos ? std::string::npos : end - at);
			OnlinePlayer p{};
			char nameBuf[64] = "", idBuf[16] = "";
			int local = 0, host = 0, muted = 0;
			// muted: game batch 120; the id on the community server: game batch 143 (2026-11-07)
			if (sscanf(line.c_str(), "%d|%63[^|]|%d|%d|%d|%15[0-9a-f]", &p.index, nameBuf, &local, &host, &muted, idBuf) >= 4)
			{
				p.name = online_utf8_clean(nameBuf);	// 2026-11-07: an older game's name may end in part of a character
				p.local = local;
				p.host = host;
				p.muted = muted;
				p.serverId = strlen(idBuf) == 12 ? idBuf : "";
				players->push_back(p);
			}
		}
	}
	return !info.empty();
}

// ---- nearby sessions (Bonjour) ----
// A host advertises its session on the local network as _gtavmp._udp with the invite in its TXT record (inv=, plus
// host=, n= players, m= the mods signature); the launcher's Join list browses for them. dns_sd needs no entitlement:
// on iOS the Info.plist names the service (NSBonjourServices) and says why (NSLocalNetworkUsageDescription).
#include <dns_sd.h>
#include <arpa/inet.h>

static dispatch_queue_t BonjourQueue()
{
	static dispatch_queue_t q = dispatch_queue_create("macport.online.bonjour", DISPATCH_QUEUE_SERIAL);
	return q;
}

// The mods folder's packs, as a short signature others compare with theirs: "count:crc" (the launcher fills it)
static std::string s_modsSignature = "0:00000000";	// as the launcher writes it (no packs)
void online_set_mods_signature(const char *signature)
{
	os_unfair_lock_lock(&s_onlineLock);
	s_modsSignature = signature ? signature : "0:00000000";
	os_unfair_lock_unlock(&s_onlineLock);
}
std::string online_mods_signature()
{
	os_unfair_lock_lock(&s_onlineLock);
	std::string s = s_modsSignature;
	os_unfair_lock_unlock(&s_onlineLock);
	return s;
}

static DNSServiceRef s_advert;
static std::string s_advertInvite;
static int s_advertPlayers = -1;
static bool s_advertLocked;

static void AdvertCallback(DNSServiceRef, DNSServiceFlags, DNSServiceErrorType err, const char *name, const char *, const char *, void *)
{
	fprintf(stderr, "[online] nearby: %s (%d)\n", err ? "not advertised" : name, err);
}

// The game's session info changed (compat_OnlineSetSessionInfo): advertise a hosted session, or stop
static void UpdateAdvert(const std::string &info)
{
	const bool host = SessionValue(info, "host") == "1" && SessionValue(info, "state") == "session";
	const std::string invite = host ? online_current_invite() : "";
	int players = 0;
	for (size_t at = 0; (at = info.find("player=", at)) != std::string::npos; at += 7)
		players++;
	const bool locked = !HostedSessionPassword().empty();	// 2026-11-01; batch 153: the session's, not the player's
	dispatch_async(BonjourQueue(), ^{
		if (invite == s_advertInvite && players == s_advertPlayers && locked == s_advertLocked)
			return;
		if (s_advert)
		{
			DNSServiceRefDeallocate(s_advert);
			s_advert = NULL;
		}
		s_advertInvite = invite;
		s_advertPlayers = players;
		s_advertLocked = locked;
		if (invite.empty())
			return;
		char name[32] = "";
		compat_OnlineProfile(NULL, name, sizeof(name));
		TXTRecordRef txt;
		char buf[600];
		TXTRecordCreate(&txt, sizeof(buf), buf);
		TXTRecordSetValue(&txt, "v", 1, "1");
		TXTRecordSetValue(&txt, "inv", (uint8_t)invite.size(), invite.c_str());
		TXTRecordSetValue(&txt, "host", (uint8_t)strlen(name), name);
		const std::string n = std::to_string(players), mods = online_mods_signature();
		TXTRecordSetValue(&txt, "n", (uint8_t)n.size(), n.c_str());
		TXTRecordSetValue(&txt, "m", (uint8_t)mods.size(), mods.c_str());
		if (locked)
			TXTRecordSetValue(&txt, "pw", 1, "1");	// 2026-11-01: a password to join with
		const std::string service = std::string(name) + "'s session";
		DNSServiceErrorType err = DNSServiceRegister(&s_advert, 0, kDNSServiceInterfaceIndexAny, service.c_str(), "_gtavmp._udp", NULL, NULL,
			htons(6672), TXTRecordGetLength(&txt), TXTRecordGetBytesPtr(&txt), AdvertCallback, NULL);
		TXTRecordDeallocate(&txt);
		if (err == kDNSServiceErr_NoError)
			DNSServiceSetDispatchQueue(s_advert, BonjourQueue());
		else
			s_advert = NULL;
	});
}

// The launcher's list: what the browse found, resolved (name, players, invite, mods)
static std::vector<OnlineNearby> s_nearby;
static DNSServiceRef s_browse;
static std::vector<DNSServiceRef> s_resolves;

static std::string TxtString(const unsigned char *txt, uint16_t len, const char *key)
{
	uint8_t vlen = 0;
	const void *v = TXTRecordGetValuePtr(len, txt, key, &vlen);
	return v ? std::string((const char *)v, vlen) : "";
}

static void ResolveCallback(DNSServiceRef ref, DNSServiceFlags, uint32_t, DNSServiceErrorType err, const char *, const char *, uint16_t,
                            uint16_t txtLen, const unsigned char *txt, void *context)
{
	std::string *service = (std::string *)context;
	if (!err)
	{
		OnlineNearby n;
		n.service = *service;
		n.host = TxtString(txt, txtLen, "host");
		n.invite = TxtString(txt, txtLen, "inv");
		n.mods = TxtString(txt, txtLen, "m");
		n.players = atoi(TxtString(txt, txtLen, "n").c_str());
		n.locked = TxtString(txt, txtLen, "pw") == "1";
		os_unfair_lock_lock(&s_onlineLock);
		bool replaced = false;
		for (OnlineNearby &o : s_nearby)
			if (o.service == n.service) { o = n; replaced = true; }
		if (!replaced && !n.invite.empty())
			s_nearby.push_back(n);
		os_unfair_lock_unlock(&s_onlineLock);
	}
	delete service;
	for (size_t i = 0; i < s_resolves.size(); i++)
		if (s_resolves[i] == ref) { s_resolves.erase(s_resolves.begin() + (long)i); break; }
	DNSServiceRefDeallocate(ref);
}

static void BrowseCallback(DNSServiceRef, DNSServiceFlags flags, uint32_t iface, DNSServiceErrorType err, const char *name, const char *type,
                           const char *domain, void *)
{
	if (err)
		return;
	if (!(flags & kDNSServiceFlagsAdd))
	{
		os_unfair_lock_lock(&s_onlineLock);
		for (size_t i = 0; i < s_nearby.size(); i++)
			if (s_nearby[i].service == name) { s_nearby.erase(s_nearby.begin() + (long)i); break; }
		os_unfair_lock_unlock(&s_onlineLock);
		return;
	}
	DNSServiceRef resolve = NULL;
	if (DNSServiceResolve(&resolve, 0, iface, name, type, domain, ResolveCallback, new std::string(name)) == kDNSServiceErr_NoError)
	{
		DNSServiceSetDispatchQueue(resolve, BonjourQueue());
		s_resolves.push_back(resolve);
	}
}

void online_browse(bool on)
{
	dispatch_async(BonjourQueue(), ^{
		if (on && !s_browse)
		{
			if (DNSServiceBrowse(&s_browse, 0, kDNSServiceInterfaceIndexAny, "_gtavmp._udp", NULL, BrowseCallback, NULL) == kDNSServiceErr_NoError)
				DNSServiceSetDispatchQueue(s_browse, BonjourQueue());
			else
				s_browse = NULL;
		}
		else if (!on && s_browse)
		{
			DNSServiceRefDeallocate(s_browse);
			s_browse = NULL;
			for (DNSServiceRef r : s_resolves)
				DNSServiceRefDeallocate(r);
			s_resolves.clear();
			os_unfair_lock_lock(&s_onlineLock);
			s_nearby.clear();
			os_unfair_lock_unlock(&s_onlineLock);
		}
	});
}

std::vector<OnlineNearby> online_nearby()
{
	os_unfair_lock_lock(&s_onlineLock);
	std::vector<OnlineNearby> v = s_nearby;
	os_unfair_lock_unlock(&s_onlineLock);
	return v;
}

// ---- the launcher's "Edit your character": the game opens the creator before it places the player ----
static bool s_creatorAtStart;
void online_creator_at_start(bool on) { s_creatorAtStart = on; }
COMPAT_EXPORT int compat_OnlineCreatorAtStart(void) { return s_creatorAtStart ? 1 : 0; }

// ---- the host's router: the game's UDP port opened to the internet (NAT-PMP, PCP or UPnP through mDNSResponder) ----
// The invite then carries the router's external address (the game's peer address, rlpresence/peeraddress.cpp batch
// 99), so players elsewhere reach this host directly; those who can't reach each other go through it (the game's peer
// relay). Behind carrier NAT (most phones on mobile data) or with UPnP/NAT-PMP off, only the local network works.
static DNSServiceRef s_mapping;
static uint16_t s_mappedInternal, s_mappedExternal;
static uint32_t s_mappedIp;		// host byte order, 0: none (yet)
static int s_mappingState;		// 0 not asked, 1 waiting, 2 open, 3 refused

static void MappingCallback(DNSServiceRef, DNSServiceFlags, uint32_t, DNSServiceErrorType err, uint32_t externalAddress, DNSServiceProtocol,
                            uint16_t internalPort, uint16_t externalPort, uint32_t ttl, void *)
{
	const uint32_t ip = ntohl(externalAddress);
	const bool ok = !err && ip && ntohs(externalPort);
	// a private external address (another router in front of this one) isn't reachable from the internet either
	const bool privateIp = (ip >> 24) == 10 || (ip >> 20) == 0xAC1 || (ip >> 16) == 0xC0A8 || (ip >> 22) == (100 << 2 | 1);
	os_unfair_lock_lock(&s_onlineLock);
	s_mappedIp = ok && !privateIp ? ip : 0;
	s_mappedExternal = ok ? ntohs(externalPort) : 0;
	s_mappingState = ok && !privateIp ? 2 : 3;
	os_unfair_lock_unlock(&s_onlineLock);
	fprintf(stderr, "[online] router: %s (UDP %u -> %u.%u.%u.%u:%u, error %d, ttl %u)\n", ok && !privateIp ? "port open" : "no port",
	        ntohs(internalPort), ip >> 24, (ip >> 16) & 255, (ip >> 8) & 255, ip & 255, ntohs(externalPort), err, ttl);
}

// The game: start the mapping for its bound UDP port (once); then, the router's answer. 1 = open (ip host order, port),
// 0 = refused or none, -1 = still waiting
COMPAT_EXPORT int compat_OnlinePublicAddress(unsigned short internalPort, unsigned *ip, unsigned short *port)
{
	if (compat_OnlineMode() == 0 || compat_P2pActive() == 1)	// batch 103: p2p.cpp opens its own socket's port
		return 0;
	os_unfair_lock_lock(&s_onlineLock);
	const bool start = internalPort && s_mappingState == 0;
	if (start)
	{
		s_mappingState = 1;
		s_mappedInternal = internalPort;
	}
	const int state = s_mappingState;
	if (ip) *ip = s_mappedIp;
	if (port) *port = s_mappedExternal;
	os_unfair_lock_unlock(&s_onlineLock);
	if (start)
		dispatch_async(BonjourQueue(), ^{
			if (DNSServiceNATPortMappingCreate(&s_mapping, 0, 0, kDNSServiceProtocol_UDP, htons(internalPort), htons(internalPort), 0,
			                                   MappingCallback, NULL) == kDNSServiceErr_NoError)
				DNSServiceSetDispatchQueue(s_mapping, BonjourQueue());
			else
			{
				os_unfair_lock_lock(&s_onlineLock);
				s_mappingState = 3;
				os_unfair_lock_unlock(&s_onlineLock);
			}
		});
	return state == 2 ? 1 : state == 1 ? -1 : 0;
}
