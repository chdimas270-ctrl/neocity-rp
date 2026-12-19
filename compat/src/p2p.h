// GTA Online sandbox, players on other networks (2026-10-29, batch 103): p2p.cpp's functions for online.mm, the
// launcher's GTA Online page and the trainer's
#pragma once
#include <string>
#include <vector>

// What a player typed or pasted: a session code ("K7Q2-M9XD-4PWA", any case, dashes or spaces or none), an invite
// ("gtavmp:2.<code>.<the host's addresses>") or a message with either. The join target, "" if there's none in it.
std::string p2p_read_target(const char *text);
std::string p2p_target_code(const std::string &target);	// its code as shown ("K7Q2-M9XD-4PWA"), "" if none
std::string p2p_new_code();								// a new code: 12 characters, 60 random bits
std::string p2p_pretty_code(const std::string &code);	// "K7Q2M9XD4PWA" -> "K7Q2-M9XD-4PWA"

// online.mm: the game's session as it reports it (every second when it changes). A host's session opens to players
// elsewhere under the host's code; a member's p2p session ends when the game leaves its session.
void p2p_game_session(const std::string &state, bool host, const std::string &gameInfo, const std::string &code);
std::string p2p_invite();	// the hosted session's invite, "" when not hosting
// 2026-11-12 (batch 153): the code of the session this device is in, hosting or not ("" none), and whether it's the
// community server's own session. Takes p2p's lock: call it without online.mm's (that one goes under p2p's)
std::string p2p_current_session(bool *serversOwn);
// batch 153 (2026-11-13): the weapons the community server's operator allows in its own session (game macport_jobs.cpp
// MWR_* bits, compat online.h ONLINE_WEAPON_*), -1 when the hosts decide (or a server before today says nothing)
long long p2p_server_weapons();
std::string p2p_server_room();	// batch 157: the community server's own session's code (12 characters), "" none

// For the trainer's GTA Online page and the launcher
struct P2pPlayer { std::string name; int route; int rttMs; };	// route: 0 connecting, 1 directly, 2 through the host, 3 through the server
struct P2pView
{
	int role = 0;		// 0 no session, 1 hosting, 2 joining or joined
	int join = 0;		// 0 -, 1 looking for the host, 2 getting its session, 3 joined, -1 failed
	std::string code;	// the session's code, as shown
	std::string host;	// the host's name, once found
	std::string status;	// a sentence: how joining goes, why it failed, how this device reaches players elsewhere
	std::string server;	// 2026-10-31: the community server this session uses (its name), "" none
	std::vector<P2pPlayer> players;
};
P2pView p2p_view();
std::vector<std::string> p2p_join_log();	// 2026-10-30: what joining did, a line each with its time ("  3.2 s  ...")

// A community server (2026-10-31, the user: "a self hosted online server solution for those who have a spare pc to run
// it on"; tools/online_server): joins by code at once, a relay for players who can't reach each other, a list of
// sessions their hosts made public. online.mm keeps the player's choices (Online/profile.json) and hands them here.
void p2p_set_server(const std::string &spec);	// "host" or "host:port" (7788 if none), "" none
void p2p_set_server_password(const std::string &password);	// 2026-11-12: the server's join password, "" none
// batch 157 (2026-11-19): forCode, the session code the listing was worked out for: the server hears it only while this
// device hosts under that code (a listing made a moment before p2p switched sessions never goes out with the new one)
void p2p_set_listing(bool listed, int players, const std::string &mods, const std::string &build, const std::string &note,
                     const std::string &forCode);	// the host's
struct P2pServerView
{
	std::string spec;		// as the player gave it
	std::string name;		// the server's own, once it answered
	std::string status;		// a sentence: connected (with its round trip), looking it up, no answer, ...
	int state = 0;			// 0 none, 1 looking it up or asking, 2 connected, -1 no address / no answer / refused
	int rttMs = -1, sessions = 0, players = 0;
	std::string playerId;	// 2026-11-03: this player's id there (what its operator lists and bans by), once it answered
	bool needsPassword = false;	// 2026-11-12: the server has a join password this device doesn't have (none, or a wrong one)
};
P2pServerView p2p_server_view();
struct P2pListed { std::string code, name, build, mods, note; int players = 0, maxPlayers = 0, minutes = 0; };
std::string p2p_whole_utf8(const std::string &s);	// 2026-11-09: s without a character cut at its end (a bad byte elsewhere: "?")
std::vector<P2pListed> p2p_server_sessions();	// its public sessions; asks the server again while the launcher calls it
std::string p2p_server_target(const std::string &code);	// a join target for a listed session: its code and this server
