// GTA Online sandbox: sessions with players on other networks, and no server of the port's own (2026-10-29, the user:
// "lets make a way for users to play on different networks on gta online ios/macos. decentralized, no servers
// ran/hosted by me as a creator of the port"). Batch 103 (netsocket_pc.cpp, nethardware_pc.cpp) sends the sandbox's
// game socket here; story mode never comes here.
//
// The game keeps its LAN sessions (batch 99). It sees a LAN where each player's device has an address of its own,
// 10.x.y.z from a random node id, and this file carries its packets (1024 bytes at most) between the devices over one
// UDP socket, IPv6 and IPv4:
// - straight from device to device whenever they can reach each other: the same network, IPv6, a port the router
//   opened (NAT-PMP / PCP / UPnP), or a hole punched through both NATs: both send to each other's addresses every
//   300 ms until answers come back, and the address one side sees the other's packets come from is tried too;
// - through the host's device for two players who can't: the host relays their packets.
// Players find each other with no server of the port's:
// - a host has a session code (12 characters, "K7Q2-M9XD-4PWA", kept in its profile). Hashes of the code name the
//   session in the BitTorrent DHT, the table millions of BitTorrent programs keep together, with no owner: the host
//   announces its address under one hash and asks every few seconds who announced under the other, where joiners
//   announce theirs; both sides then send to each other, which opens both NATs;
// - public STUN servers (Google's, Cloudflare's, as WebRTC uses them) tell a device the address its NAT gives it;
// - an invite (the code and the host's addresses) reaches a host that's reachable at once, the DHT aside; Bonjour
//   (online.mm) offers it to players on the same Wi-Fi.
// Every packet carries a MAC keyed by the code, so only players with the code take part (the game encrypts its own
// traffic too, netP2pCrypt). DHT nodes and STUN servers see this device's IP address, never the player's profile.
//
// A community server (2026-10-31, the user: "players want a better online server optimization if possible. also maybe
// a self hosted online server solution for those who have a spare pc to run it on"): tools/online_server, run by a group
// on a spare PC, never the port's. A player who names one (launcher › Settings › GTA Online) registers with it while in
// a session: the host under the DHT's name for its session, so a joiner asks the server and has the host's addresses
// at once; the server is also one more way to each player (C_SERVER: packets go to the server wrapped with the other
// player's node, it passes them on), which works whatever the NATs, so two strict NATs (mobile data) meet through it.
// Direct paths still win when they answer (the server's costs it 25 ms in the comparison). A host may list its session
// there (its code, name, players) for the launcher's Join list. The server sees addresses, never the game: the packets it
// passes are sealed with the code's key. An invite names the host's server, so a friend needn't set it.
// The same day, for every session: a path in use that stops answering is replaced after 3.5 s when another answers
// (6.5 s before; the game throttles its updates while its packets go unanswered), a changed network (Wi-Fi <-> mobile
// data) is noticed within 2 s and everything is asked again at once, and a socket iOS took away while the app was in the
// background is opened again.
#define __APPLE_USE_RFC_3542 1	// IPV6_RECVPKTINFO, in6_pktinfo
#include <CommonCrypto/CommonDigest.h>
#include <CommonCrypto/CommonHMAC.h>
#include <arpa/inet.h>
#include <ctype.h>
#include <dispatch/dispatch.h>
#include <dns_sd.h>
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netdb.h>
#include <netinet/in.h>
#include <os/lock.h>
#include <poll.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/uio.h>
#include <time.h>
#include <unistd.h>
#include <algorithm>
#include <atomic>
#include <string>
#include <thread>
#include <vector>
#include "p2p.h"

#define COMPAT_EXPORT extern "C" __attribute__((visibility("default")))

extern "C" int compat_OnlineMode(void);
extern "C" int compat_OnlineFreemode(void);	// batch 159: online.mm (the local GTA Online)
extern "C" bool compat_OnlineProfile(unsigned long long *id, char *name, unsigned nameLen);
extern "C" void compat_OnlineDeviceSecret(unsigned char out[16]);	// 2026-11-03: online.mm
void online_command(const char *command);	// online.mm: a command for the game (macport_online.cpp)

namespace {

uint32_t Now() { return (uint32_t)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000ull) | 1; }	// never 0: "never"
bool Since(uint32_t t, uint32_t now, uint32_t ms) { return !t || (int32_t)(now - t) >= (int32_t)ms; }
bool Reached(uint32_t until, uint32_t now) { return (int32_t)(now - until) >= 0; }

bool s_verbose;
// MACPORT_P2P_LOG_TIME (2026-10-31, tests): each line with the seconds since this process began, to time failovers
const bool s_logTime = getenv("MACPORT_P2P_LOG_TIME") != NULL;
void LogTime() { if (s_logTime) fprintf(stderr, "%8.3f ", clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9); }
#define P2PLOG(...) (LogTime(), fprintf(stderr, "[p2p] " __VA_ARGS__))
#define P2PVLOG(...) do { if (s_verbose) { LogTime(); fprintf(stderr, "[p2p] " __VA_ARGS__); } } while (0)

// ---- addresses ----

struct Addr
{
	uint8_t v6 = 0;			// 0: IPv4, in ip[0..3]
	uint8_t ip[16] = {};
	uint16_t port = 0;		// host order; 0: none
	bool Valid() const { return port != 0; }
	bool operator==(const Addr &o) const { return v6 == o.v6 && port == o.port && !memcmp(ip, o.ip, v6 ? 16 : 4); }
	bool operator!=(const Addr &o) const { return !(*this == o); }
	bool SameIp(const Addr &o) const { return v6 == o.v6 && !memcmp(ip, o.ip, v6 ? 16 : 4); }
	uint32_t V4() const { return (uint32_t)ip[0] << 24 | (uint32_t)ip[1] << 16 | (uint32_t)ip[2] << 8 | ip[3]; }
	bool PrivateV4() const	// RFC 1918, carrier NAT's 100.64/10, link-local, loopback
	{
		const uint32_t a = V4();
		return !v6 && ((a >> 24) == 10 || (a >> 20) == 0xAC1 || (a >> 16) == 0xC0A8 || (a >> 22) == (100u << 2 | 1) ||
		               (a >> 16) == 0xA9FE || (a >> 24) == 127 || a == 0);
	}
	bool GlobalV6() const { return v6 && (ip[0] & 0xE0) == 0x20; }
	static Addr From(const sockaddr *sa)
	{
		Addr a;
		if (sa->sa_family == AF_INET)
		{
			const sockaddr_in *s = (const sockaddr_in *)sa;
			memcpy(a.ip, &s->sin_addr, 4);
			a.port = ntohs(s->sin_port);
		}
		else if (sa->sa_family == AF_INET6)
		{
			const sockaddr_in6 *s = (const sockaddr_in6 *)sa;
			if (IN6_IS_ADDR_V4MAPPED(&s->sin6_addr))
				memcpy(a.ip, s->sin6_addr.s6_addr + 12, 4);
			else
			{
				a.v6 = 1;
				memcpy(a.ip, &s->sin6_addr, 16);
			}
			a.port = ntohs(s->sin6_port);
		}
		return a;
	}
	static Addr V4At(const uint8_t *six)	// the DHT's compact form: 4 bytes of IP, 2 of port
	{
		Addr a;
		memcpy(a.ip, six, 4);
		a.port = (uint16_t)(six[4] << 8 | six[5]);
		return a;
	}
	std::string Str() const
	{
		char ip[INET6_ADDRSTRLEN] = "", out[INET6_ADDRSTRLEN + 10];
		inet_ntop(v6 ? AF_INET6 : AF_INET, this->ip, ip, sizeof(ip));
		snprintf(out, sizeof(out), v6 ? "[%s]:%u" : "%s:%u", ip, port);
		return out;
	}
};

// ---- bytes ----

struct Out
{
	uint8_t b[1500];
	size_t n = 0;
	void U8(uint8_t v) { if (n < sizeof(b)) b[n++] = v; }
	void U16(uint16_t v) { U8((uint8_t)(v >> 8)); U8((uint8_t)v); }
	void U32(uint32_t v) { U16((uint16_t)(v >> 16)); U16((uint16_t)v); }
	void U64(uint64_t v) { U32((uint32_t)(v >> 32)); U32((uint32_t)v); }
	void Put(const void *d, size_t len) { len = std::min(len, sizeof(b) - n); memcpy(b + n, d, len); n += len; }
};

struct In
{
	const uint8_t *p, *e;
	bool ok = true;
	In(const uint8_t *p, const uint8_t *e) : p(p), e(e) {}
	const uint8_t *Take(size_t len)
	{
		if (!ok || (size_t)(e - p) < len) { ok = false; return NULL; }
		const uint8_t *q = p;
		p += len;
		return q;
	}
	uint8_t U8() { const uint8_t *q = Take(1); return q ? q[0] : 0; }
	uint16_t U16() { const uint8_t *q = Take(2); return q ? (uint16_t)(q[0] << 8 | q[1]) : 0; }
	uint32_t U32() { const uint32_t hi = U16(); return hi << 16 | U16(); }
	uint64_t U64() { const uint64_t hi = U32(); return hi << 32 | U32(); }
};

// An address another device may reach this one at, and how it was learnt
// C_SERVER (2026-10-31): a community server; as a player's path, through it; in an invite, the host's server
enum : uint8_t { C_LAN = 1, C_PUBLIC, C_ROUTER, C_V6, C_SEEN, C_DHT, C_SERVER };
struct Cand { Addr a; uint8_t kind = 0; };

const char *KindName(uint8_t kind)
{
	switch (kind)
	{
	case C_LAN: return "same network";
	case C_PUBLIC: return "public address";
	case C_ROUTER: return "router's port";
	case C_V6: return "IPv6";
	case C_SEEN: return "punched";
	case C_DHT: return "DHT address";
	case C_SERVER: return "the server's relay";
	}
	return "address";
}

void PutCand(Out &o, const Addr &a, uint8_t kind)
{
	o.U8((uint8_t)(kind << 1 | a.v6));
	o.Put(a.ip, a.v6 ? 16 : 4);
	o.U16(a.port);
}

bool GetCand(In &in, Cand *c)
{
	const uint8_t t = in.U8();
	*c = Cand();
	c->kind = t >> 1;
	c->a.v6 = t & 1;
	if (const uint8_t *ip = in.Take(c->a.v6 ? 16 : 4))
		memcpy(c->a.ip, ip, c->a.v6 ? 16 : 4);
	c->a.port = in.U16();
	return in.ok;
}

// ---- session codes, invites ----

const char kCodeDigits[] = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";	// Crockford's base 32: no I, L, O or U to misread

int CodeDigit(char c)
{
	c = (char)toupper((unsigned char)c);
	if (c == 'O')
		c = '0';
	if (c == 'I' || c == 'L')
		c = '1';
	const char *at = c ? strchr(kCodeDigits, c) : NULL;
	return at ? (int)(at - kCodeDigits) : -1;
}

// Exactly 12 code digits in s (dashes and spaces between them are fine): the code, else ""
std::string CodeFrom(const char *s, size_t len)
{
	std::string code;
	for (size_t i = 0; i < len; i++)
	{
		if (s[i] == '-' || s[i] == ' ')
			continue;
		const int d = CodeDigit(s[i]);
		if (d < 0 || code.size() >= 12)
			return "";
		code += kCodeDigits[d];
	}
	return code.size() == 12 ? code : "";
}

const char kB64[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";	// base64url, no padding

std::string B64(const uint8_t *d, size_t n)
{
	std::string s;
	for (size_t i = 0; i < n; i += 3)
	{
		const uint32_t v = (uint32_t)d[i] << 16 | (i + 1 < n ? d[i + 1] << 8 : 0) | (i + 2 < n ? d[i + 2] : 0);
		s += kB64[v >> 18];
		s += kB64[(v >> 12) & 63];
		if (i + 1 < n)
			s += kB64[(v >> 6) & 63];
		if (i + 2 < n)
			s += kB64[v & 63];
	}
	return s;
}

std::string UnB64(const char *s, size_t n)
{
	std::string out;
	uint32_t acc = 0;
	int bits = 0;
	for (size_t i = 0; i < n; i++)
	{
		const char *at = strchr(kB64, s[i]);
		if (!at || !s[i])
			break;
		acc = acc << 6 | (uint32_t)(at - kB64);
		bits += 6;
		if (bits >= 8)
		{
			bits -= 8;
			out += (char)((acc >> bits) & 0xFF);
		}
	}
	return out;
}

// A code, or an invite's code and addresses, in text; false if neither is in it
bool ParseTarget(const char *text, std::string *code, std::vector<Cand> *addrs)
{
	if (!text)
		return false;
	if (const char *p = strstr(text, "gtavmp:2."))
	{
		p += 9;
		if (strnlen(p, 12) < 12 || (*code = CodeFrom(p, 12)).empty())
			return false;
		p += 12;
		if (*p == '.' && addrs)
		{
			p++;
			size_t n = 0;
			while (isalnum((unsigned char)p[n]) || p[n] == '-' || p[n] == '_')
				n++;
			const std::string raw = UnB64(p, n);
			In in((const uint8_t *)raw.data(), (const uint8_t *)raw.data() + raw.size());
			const int count = in.U8();
			for (int i = 0; i < count && i < 8; i++)
			{
				Cand c;
				if (GetCand(in, &c) && c.a.Valid())
					addrs->push_back(c);
			}
		}
		return true;
	}
	// typed: the whole text is a code ("k7q2 m9xd 4pwa"); else a word of 12 code digits with dashes in a message
	const char *b = text, *e = text + strlen(text);
	while (b < e && isspace((unsigned char)*b))
		b++;
	while (e > b && isspace((unsigned char)e[-1]))
		e--;
	if (!(*code = CodeFrom(b, (size_t)(e - b))).empty())
		return true;
	for (const char *p = text; *p;)
	{
		while (*p && !isalnum((unsigned char)*p))
			p++;
		const char *w = p;
		while (*p && (isalnum((unsigned char)*p) || *p == '-'))
			p++;
		if (p > w && !(*code = CodeFrom(w, (size_t)(p - w))).empty())
			return true;
	}
	return false;
}

// ---- the state ----

struct Path
{
	Addr a;
	uint8_t kind = 0;
	bool hasLocal6 = false;
	uint8_t local6[16] = {};	// IPv6: the address of this device's it reached; replies leave from it (firewalls match)
	uint32_t sentMs = 0, heardMs = 0, ackMs = 0;
	int rtt = -1;
};

struct Peer
{
	uint64_t node = 0;
	uint32_t vip = 0;
	uint16_t vport = 0;
	char name[32] = "";
	bool hub = false;
	std::vector<Path> paths;
	int best = -1;				// the path in use; -1: none (through the host, when there's one)
	uint32_t addedMs = 0, heardMs = 0, probeMs = 0, connectMs = 0, relayedMs = 0, debugMs = 0;
	bool introduced = false;	// the host: introduced to the others once it answered
};

struct Probe { Addr a; uint8_t kind; uint32_t untilMs, sentMs, every; };	// an address with no known player yet

struct Stun { Addr server; uint8_t tx[12] = {}; uint32_t sentMs = 0, gotMs = 0, roundMs = 0; int tries = 0; Addr mapped; };

struct DhtNode { uint8_t id[20] = {}; bool hasId = false, secure = false, announced = false; Addr a; uint8_t state = 0; uint32_t sentMs = 0, seenMs = 0; std::string token; };
enum { DN_NEW, DN_ASKED, DN_ANSWERED, DN_FAILED };
struct Lookup
{
	uint8_t target[20] = {};
	bool running = false, announce = false;
	uint32_t startMs = 0, pollMs = 0;
	std::vector<DhtNode> nodes, nearest;	// nearest: the closest that answered, after it ended (polled, announced to)
	int found = 0, asked = 0;
	bool retried = false;
};
struct DhtTx { uint16_t tid; int lookup; Addr a; uint32_t sentMs; bool poll; };

enum { L_HOST, L_JOIN };	// the DHT's two names for a session: where the host is, where joiners are
enum { R_NONE, R_HOST, R_MEMBER };
enum { J_NONE, J_LOOKING, J_CONNECTING, J_READY, J_HOST_IT, J_FAILED = -1 };	// J_HOST_IT: the server's own session has no host, this device is next (2026-11-01)
enum : uint8_t { M_HELLO = 1, M_ACK, M_DATA, M_INTRO, M_INFO_REQ, M_INFO, M_BYE, M_CONNECT };
const uint8_t kMagic = 0xA7;
const size_t kHead = 14, kMac = 8;	// magic, type, network id, sender's node id; the MAC at the end

// A community server's packets (tools/online_server/gtav_online_server.py has the same): magic, type, version, body
enum : uint8_t { SV_HELLO = 1, SV_WELCOME, SV_LOOKUP, SV_FOUND, SV_PEER, SV_RELAY, SV_RELAYED, SV_LIST, SV_LISTED, SV_BYE,
                 SV_REMOVED };	// 2026-11-03: the server's operator took a player out (this device or another)
const uint8_t kServerMagic = 0xA8, kServerVersion = 1;
const uint16_t kServerPort = 7788;
const size_t kServerHello = 160;	// a hello is padded to this: the server's answer to an unproven address is smaller
enum { SS_NONE, SS_RESOLVING, SS_ASKING, SS_REGISTERED, SS_UNREACHABLE, SS_REFUSED, SS_NO_ADDRESS, SS_BANNED,
       SS_PASSWORD };	// 2026-11-12: the server has a join password and this device gave none or a wrong one
struct Server
{
	std::string spec;			// in use: what `a` comes from ("" none)
	Addr a, session;			// a: the player's server; session: the joined invite's (this session only), first
	bool resolving = false;
	uint32_t resolveMs = 0;		// looked up again every 10 minutes (a server on a dynamic DNS name)
	uint8_t secret[16] = {};	// says it's this device again when its address changes (the server moves its place)
	uint8_t cookie[16] = {};	// the server's proof this device gets its answers at its address
	bool hasCookie = false;
	Addr cookieFrom;
	int state = SS_NONE, tries = 0, rtt = -1, sessions = 0, players = 0;
	uint32_t helloMs = 0, welcomeMs = 0, askMs = 0;
	bool inSession = false;		// registered with this session's network id
	std::string name;
	Addr seen;					// this device as the server sees it
	uint32_t lookupMs = 0;
	bool found = false, missNoted = false;
	std::vector<P2pListed> list, listNext;	// listNext: pages coming in
	uint32_t listMs = 0, listWantMs = 0;
	uint32_t sentNet = 0;		// the network id the last hello registered
	std::string room;			// 2026-11-01: the server's own session's code (its welcome), "" none
	long long weapons = -1;		// batch 153: the weapons its operator allows in its own session (its welcome), -1 the hosts decide
	// 2026-11-03 (a server's operator: "kick disruptive players, and cross-session ban users by stable client IDs"):
	// the device's own secret (profile.json, never sent) the player's id on a server is made from (PlayerId), and the
	// server's ban of this device (W_BANNED): minutes left (0 for good, -1 none) and why
	uint8_t devSecret[16] = {};
	bool hasDevSecret = false;
	int banMinutes = -1, banKind = 2;	// banKind: 1 a kick (from the server's session), 2 a ban (from the server)
	std::string banWhy;
	// the player's choices (online.mm), taken from Pending at each tick
	bool listed = false;
	int listPlayers = 1;
	std::string mods, build, note;
	std::string listCode;	// batch 157: the code the listing is for (p2p_set_listing's forCode)
	std::string password;	// 2026-11-12: the server's join password as the player typed it ("" none): its hellos are signed with it
};
struct Pending	// set by online.mm, the launcher and the trainer under its own lock: never S.lock while online.mm holds its own
{
	os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
	bool changed = false;
	std::string spec, mods, build, note, password, listCode;
	bool listed = false;
	int players = 1;
} s_pending;

struct State
{
	os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
	bool threadUp = false;
	int sock = -1, family = AF_INET6;
	uint16_t port = 0;			// the UDP port for the internet
	struct GameSocket { uint16_t port; int gameFd, myFd; };
	std::vector<GameSocket> sockets;	// the game's sockets, each a local pair: its main one (rline's, 2766 in this
	uint16_t gamePort = 6672;			// build) and rlSessionManager's LAN listener (4660); gamePort: the last one's
	uint64_t node = 0;
	uint32_t vip = 0;			// on the virtual LAN, host order
	char name[32] = "";
	// the session
	int role = R_NONE;
	std::string code;
	uint8_t key[32] = {};
	uint32_t netId = 0;
	uint8_t hash[2][20] = {};
	std::string gameInfo;		// the host's: its game's session info (rlSessionInfo); a member's: the host's, from INFO
	std::string hostName;
	int hostPlayers = 0;
	int join = J_NONE;
	std::string why;			// J_FAILED: why
	std::vector<std::string> joinLog;	// 2026-10-30: what joining did, a line each with its time (JoinNote)
	uint32_t joinLogMs = 0;
	uint32_t joinMs = 0, infoMs = 0, connectMs = 0;
	bool hostAddrs = false;		// a member: the invite or the DHT gave the host's addresses
	// 2026-11-03: players the server's operator took out of this session (their node: nothing to or from it), and this
	// device's own removal from the server's session: that code, until when (Now(); 0 with forGood: for good)
	std::vector<uint64_t> blocked;
	std::string removedRoom, removedText;
	uint32_t removedUntilMs = 0;
	bool removedForGood = false;
	std::string lastState;		// the game's session state, as last reported
	std::string roomHost;		// 2026-11-01: the server named this device its own session's host: the game hosts under it next
	std::string lastRoom;		// 2026-11-01: the server's session the game was last in (it goes back in when it drops out)
	bool inGameSession = false;
	std::vector<Peer> peers;
	std::vector<Probe> probes;
	std::vector<std::pair<Addr, uint32_t>> tried;	// the host: joiners' DHT addresses and when it last sent to them
	std::vector<std::pair<Addr, uint32_t>> sources;	// DHT addresses and a node that gave each (a second one: likelier real)
	uint32_t relayed = 0;
	// this device's addresses
	std::vector<Cand> local;
	uint32_t localMs = 0;
	std::vector<Stun> stun;
	Addr publicV4, router, seen;	// seen: this device as the host sees it
	bool symmetric = false, v6Works = false, routerAsked = false, browsing = false;
	// the DHT
	bool resolving = false, resolved = false;
	std::vector<Addr> boot;
	std::vector<DhtNode> good;		// nodes that answered lately: lookups start from them
	std::vector<Addr> poisoners;	// nodes that gave made-up addresses (IP only)
	uint8_t dhtId[20] = {};
	Lookup lookups[2];
	std::vector<DhtTx> txs;
	uint16_t tid = 0;
	uint32_t hostLookupMs = 0, joinLookupMs = 0, startMs = 0;
	int dhtAnswers = 0;
	// 2026-10-31: a community server; this device's networks as last seen (a change asks everything again); the socket
	Server srv;
	std::string netSig;
	uint32_t netCheckMs = 0, reopenMs = 0;
	bool sockBroken = false;
	// Mac tests
	bool noLan = false, noInviteAddrs = false, noDirectMembers = false, noDirectAll = false, testHairpin = false, testFilter = false;
	bool noDht = false;		// 2026-11-01: MACPORT_P2P_NO_DHT, test codes never on the public DHT
	uint32_t noDirectVip = 0;
	std::vector<std::pair<Addr, uint32_t>> sentTo;	// testFilter: where this device sent lately
};
State S;

// 2026-10-30 (testers: "better joining status logging"): a line in the joining log, with the seconds since joining began,
// for the trainer's GTA Online page (Copy the joining log) and the game's log; the state locked
void JoinNote(uint32_t now, const char *fmt, ...) __attribute__((format(printf, 2, 3)));
void JoinNote(uint32_t now, const char *fmt, ...)
{
	char text[320];
	va_list args;
	va_start(args, fmt);
	vsnprintf(text, sizeof(text), fmt, args);
	va_end(args);
	if (!S.joinLogMs)
		S.joinLogMs = now;
	char line[352];
	snprintf(line, sizeof(line), "%5.1f s  %s", (now - S.joinLogMs) / 1000.0, text);
	if (S.joinLog.size() >= 40)
		S.joinLog.erase(S.joinLog.begin() + 1);	// the first line (what was joined) stays
	S.joinLog.push_back(line);
	P2PLOG("join: %s\n", text);
}
std::atomic<int> s_active{-1};

void Lock() { os_unfair_lock_lock(&S.lock); }
void Unlock() { os_unfair_lock_unlock(&S.lock); }

std::string VipStr(uint32_t v)
{
	char b[20];
	snprintf(b, sizeof(b), "%u.%u.%u.%u", v >> 24, (v >> 16) & 255, (v >> 8) & 255, v & 255);
	return b;
}

void EnsureNode()
{
	if (S.node)
		return;
	while (!S.node)
		arc4random_buf(&S.node, sizeof(S.node));
	// 10.x.y.z: three bytes of the node id (z neither 0 nor 255). Two players in a session sharing one: 1 in 500,000
	const uint32_t h = (uint32_t)(S.node ^ (S.node >> 32));
	S.vip = 10u << 24 | (h & 0xFFFF00) | (1 + (h & 0xFF) % 254);
	arc4random_buf(S.dhtId, sizeof(S.dhtId));
	s_verbose = getenv("MACPORT_P2P_LOG") != NULL;
	S.noLan = getenv("MACPORT_P2P_NO_LAN") != NULL;
	S.noInviteAddrs = getenv("MACPORT_P2P_NO_INVITE_ADDRS") != NULL;
	if (const char *v = getenv("MACPORT_P2P_NO_DIRECT"))	// a.b.c.d or "members": never straight to them (the host relays)
	{
		in_addr a;
		if (inet_pton(AF_INET, v, &a) == 1)
			S.noDirectVip = ntohl(a.s_addr);
		S.noDirectMembers = !strcmp(v, "members");
		S.noDirectAll = !strcmp(v, "all");	// 2026-10-31: no direct path at all (two strict NATs): a server's relay or nothing
	}
	arc4random_buf(S.srv.secret, sizeof(S.srv.secret));
	// two games on one Mac behind a router that doesn't loop its public address back (this one): TEST_HAIRPIN sends
	// what goes to this device's public IP to 127.0.0.1 instead (the router keeps ports), TEST_FILTER drops what comes
	// from where this device hasn't sent lately, as a NAT does: punching through two NATs, on one machine
	S.testHairpin = getenv("MACPORT_P2P_TEST_HAIRPIN") != NULL;
	S.testFilter = getenv("MACPORT_P2P_TEST_FILTER") != NULL;
	S.noDht = getenv("MACPORT_P2P_NO_DHT") != NULL;
}

bool SentLately(const Addr &a, uint32_t now)
{
	for (const auto &x : S.sentTo)
		if (x.first == a)
			return !Since(x.second, now, 60000);
	return false;
}

// ---- sending ----

socklen_t ToSock(const Addr &a, sockaddr_storage *ss)
{
	memset(ss, 0, sizeof(*ss));
	if (S.family == AF_INET6)	// a dual-stack socket: IPv4 as ::ffff:a.b.c.d
	{
		sockaddr_in6 *s = (sockaddr_in6 *)ss;
#ifndef __ANDROID__
		s->sin6_len = sizeof(*s);
#endif
		s->sin6_family = AF_INET6;
		s->sin6_port = htons(a.port);
		if (a.v6)
			memcpy(&s->sin6_addr, a.ip, 16);
		else
		{
			s->sin6_addr.s6_addr[10] = s->sin6_addr.s6_addr[11] = 0xFF;
			memcpy(s->sin6_addr.s6_addr + 12, a.ip, 4);
		}
		return sizeof(*s);
	}
	if (a.v6)
		return 0;
	sockaddr_in *s = (sockaddr_in *)ss;
#ifndef __ANDROID__
	s->sin_len = sizeof(*s);
#endif
	s->sin_family = AF_INET;
	s->sin_port = htons(a.port);
	memcpy(&s->sin_addr, a.ip, 4);
	return sizeof(*s);
}

void SendRaw(const Addr &to, const void *d, size_t n, const uint8_t *local6 = NULL)
{
	Addr a = to;
	if (S.testHairpin && !a.v6 && S.publicV4.Valid() && a.SameIp(S.publicV4))
	{
		const uint8_t loopback[4] = { 127, 0, 0, 1 };
		memcpy(a.ip, loopback, 4);
	}
	if (S.testFilter)
	{
		const uint32_t now = Now();
		bool known = false;
		for (auto &x : S.sentTo)
			if (x.first == a)
				x.second = now, known = true;
		if (!known)
			S.sentTo.push_back({a, now});
	}
	sockaddr_storage ss;
	const socklen_t len = ToSock(a, &ss);
	if (!len || S.sock < 0)
		return;
	if (local6 && a.v6)
	{
		// from the address the other side reached: an IPv6 firewall in front of it lets in only what answers it
		iovec iov = { (void *)d, n };
		alignas(cmsghdr) char ctl[CMSG_SPACE(sizeof(in6_pktinfo))] = {};
		msghdr m = {};
		m.msg_name = &ss;
		m.msg_namelen = len;
		m.msg_iov = &iov;
		m.msg_iovlen = 1;
		m.msg_control = ctl;
		m.msg_controllen = sizeof(ctl);
		cmsghdr *c = CMSG_FIRSTHDR(&m);
		c->cmsg_level = IPPROTO_IPV6;
		c->cmsg_type = IPV6_PKTINFO;
		c->cmsg_len = CMSG_LEN(sizeof(in6_pktinfo));
		in6_pktinfo *pi = (in6_pktinfo *)CMSG_DATA(c);
		memcpy(&pi->ipi6_addr, local6, 16);
		pi->ipi6_ifindex = 0;
		if (sendmsg(S.sock, &m, 0) >= 0)
			return;
	}
	if (sendto(S.sock, d, n, 0, (const sockaddr *)&ss, len) < 0 && (errno == EPIPE || errno == ENOTCONN || errno == EBADF || errno == ENOTSOCK))
		S.sockBroken = true;	// 2026-10-31: iOS took the socket away while the app was suspended (Loop opens a new one)
}

// 2026-10-31: the community server in use (an invite's for its session, else the player's), and packets through it
Addr ServerAddr() { return S.srv.session.Valid() ? S.srv.session : S.srv.a; }
bool ServerUsable() { return S.srv.state == SS_REGISTERED && S.srv.inSession && ServerAddr().Valid(); }

void SendRelayed(uint64_t node, const uint8_t *d, size_t n)
{
	uint8_t b[1600];
	if (n + 11 > sizeof(b))
		return;
	b[0] = kServerMagic;
	b[1] = SV_RELAY;
	b[2] = kServerVersion;
	for (int i = 0; i < 8; i++)
		b[3 + i] = (uint8_t)(node >> (56 - 8 * i));
	memcpy(b + 11, d, n);
	SendRaw(ServerAddr(), b, n + 11);
}

void Begin(Out &o, uint8_t type)
{
	o.n = 0;
	o.U8(kMagic);
	o.U8(type);
	o.U32(S.netId);
	o.U64(S.node);
}

void Seal(Out &o)
{
	uint8_t mac[CC_SHA256_DIGEST_LENGTH];
	CCHmac(kCCHmacAlgSHA256, S.key, sizeof(S.key), o.b, o.n, mac);
	o.Put(mac, kMac);
}

bool Authentic(const uint8_t *p, size_t n)
{
	uint8_t mac[CC_SHA256_DIGEST_LENGTH];
	CCHmac(kCCHmacAlgSHA256, S.key, sizeof(S.key), p, n - kMac, mac);
	return !timingsafe_bcmp(mac, p + n - kMac, kMac);
}

// To a player along one of its paths: the server's wraps the packet for it
void SendVia(const Peer &p, const Path &x, Out &o)
{
	if (x.kind == C_SERVER)
		SendRelayed(p.node, o.b, o.n);
	else
		SendRaw(x.a, o.b, o.n, x.hasLocal6 ? x.local6 : NULL);
}

// ---- players ----

Peer *ByNode(uint64_t node) { for (Peer &p : S.peers) if (p.node == node) return &p; return NULL; }
Peer *ByVip(uint32_t vip) { for (Peer &p : S.peers) if (p.vip == vip) return &p; return NULL; }
Peer *Hub() { for (Peer &p : S.peers) if (p.hub) return &p; return NULL; }
Path *PathTo(Peer &p, const Addr &a) { for (Path &x : p.paths) if (x.a == a) return &x; return NULL; }

Path *AddPath(Peer &p, const Addr &a, uint8_t kind)
{
	if (!a.Valid() || (a.v6 && S.family != AF_INET6) || (!a.v6 && !a.V4()))
		return NULL;
	if (Path *x = PathTo(p, a))
		return x;
	if (kind != C_SERVER && ((S.noDirectVip && p.vip == S.noDirectVip) || (S.noDirectMembers && !p.hub) || S.noDirectAll))
		return NULL;
	if (p.paths.size() >= 12)	// the oldest that never answered makes room
	{
		size_t drop = p.paths.size();
		for (size_t i = 0; i < p.paths.size() && drop == p.paths.size(); i++)
			if (!p.paths[i].ackMs && (int)i != p.best)
				drop = i;
		if (drop == p.paths.size())
			return NULL;
		p.paths.erase(p.paths.begin() + (long)drop);
		if (p.best > (int)drop)
			p.best--;
	}
	Path x;
	x.a = a;
	x.kind = kind;
	p.paths.push_back(x);
	return &p.paths.back();
}

// A hello to an address no player answered from yet (an invite's, the DHT's: some DHT nodes make addresses up) says
// nothing of the player: no name, no addresses. Answers and hellos on a path that answered say it all.
// viaServer (2026-10-31): through the community server, to the player dstNode (an answer's "where it came from" is
// the server then: none is said)
void SendHello(const Addr &to, uint64_t dstNode, bool ack, uint32_t ts, const uint8_t *local6, bool full, bool viaServer = false)
{
	Out o;
	Begin(o, ack ? M_ACK : M_HELLO);
	o.U64(dstNode);
	o.U32(ts);			// a hello's time; an answer gives it back (the round trip)
	o.U32(S.vip);
	o.U16(S.gamePort);
	o.U8(S.role == R_HOST ? 1 : 0);
	PutCand(o, viaServer ? Addr() : to, C_SEEN);	// in an answer: where the hello came from, as this device saw it
	const size_t n = full ? std::min<size_t>(S.local.size(), 10) : 0;
	o.U8((uint8_t)n);
	for (size_t i = 0; i < n; i++)
		PutCand(o, S.local[i].a, S.local[i].kind);
	const size_t nameLen = full ? strnlen(S.name, sizeof(S.name) - 1) : 0;
	o.U8((uint8_t)nameLen);
	o.Put(S.name, nameLen);
	Seal(o);
	if (viaServer)
		SendRelayed(dstNode, o.b, o.n);
	else
		SendRaw(to, o.b, o.n, local6);
}

void SendSimple(Peer &to, uint8_t type, uint32_t value = 0, bool withValue = false)
{
	if (to.best < 0)
		return;
	Out o;
	Begin(o, type);
	if (withValue)
		o.U32(value);
	Seal(o);
	SendVia(to, to.paths[(size_t)to.best], o);
}

void SendIntro(Peer &to, const Peer &about)
{
	if (to.best < 0 || &to == &about)
		return;
	Out o;
	Begin(o, M_INTRO);
	o.U64(about.node);
	o.U32(about.vip);
	o.U16(about.vport);
	// its addresses: first the one it reaches the host from (what its NAT shows the internet), then those it told; not
	// the server (each player has its own way through it)
	std::vector<const Path *> list;
	if (about.best >= 0 && about.paths[(size_t)about.best].kind != C_SERVER)
		list.push_back(&about.paths[(size_t)about.best]);
	for (const Path &x : about.paths)
		if (list.size() < 10 && x.kind != C_SERVER && (about.best < 0 || &x != &about.paths[(size_t)about.best]))
			list.push_back(&x);
	o.U8((uint8_t)list.size());
	for (const Path *x : list)
		PutCand(o, x->a, x == list[0] && about.best >= 0 && x == &about.paths[(size_t)about.best] ? C_SEEN : x->kind);
	const size_t nameLen = strnlen(about.name, sizeof(about.name) - 1);
	o.U8((uint8_t)nameLen);
	o.Put(about.name, nameLen);
	Seal(o);
	SendVia(to, to.paths[(size_t)to.best], o);
}

// The host, once a player answers: it and every other player get each other's addresses and try them at once
void Introduce(Peer &p)
{
	for (Peer &o : S.peers)
		if (&o != &p && o.best >= 0)
		{
			SendIntro(o, p);
			SendIntro(p, o);
		}
}

// A path's round trip as the choice weighs it: the server's carries every packet twice over the internet and costs
// its owner, so a direct path a little slower still wins
int Weighed(const Path &x) { return x.rtt + (x.kind == C_SERVER ? 25 : 0); }

void ChooseBest(Peer &p, uint32_t now)
{
	// a path counts while it answers: within 6.5 s, or 3.5 s while another path answered in the last 2.5 s (2026-10-31: the
	// one in use gone quiet is given up sooner, the game throttles its updates while its packets go unanswered). Judged
	// against the newest answer on any path, not the path in use: the one given up mustn't come straight back as the
	// fastest (it did, every 40 ms, until its last answer was 6.5 s old)
	uint32_t newest = 0;
	for (const Path &x : p.paths)
		if (x.ackMs && (!newest || (int32_t)(x.ackMs - newest) > 0))
			newest = x.ackMs;
	const bool answering = newest && !Since(newest, now, 2500);
	auto counts = [&](const Path &x) { return x.ackMs && x.rtt >= 0 && !Since(x.ackMs, now, answering && x.ackMs != newest ? 3500 : 6500); };
	int best = p.best >= 0 && counts(p.paths[(size_t)p.best]) ? p.best : -1;
	for (size_t i = 0; i < p.paths.size(); i++)
	{
		const Path &x = p.paths[i];
		if ((int)i == best || !counts(x))
			continue;
		if (best < 0 || Weighed(x) + 3 < Weighed(p.paths[(size_t)best]) * 8 / 10)
			best = (int)i;
	}
	if (best == p.best)
		return;
	p.best = best;
	if (best >= 0 && p.paths[(size_t)best].kind == C_SERVER)
		P2PLOG("%s (%s): through the server %s, %d ms\n", p.name, VipStr(p.vip).c_str(), ServerAddr().Str().c_str(), p.paths[(size_t)best].rtt);
	else if (best >= 0)
		P2PLOG("%s (%s): directly, %s %s, %d ms\n", p.name, VipStr(p.vip).c_str(), KindName(p.paths[(size_t)best].kind),
		       p.paths[(size_t)best].a.Str().c_str(), p.paths[(size_t)best].rtt);
	else
	{
		P2PLOG("%s (%s): no direct way%s\n", p.name, VipStr(p.vip).c_str(), S.role == R_MEMBER && !p.hub ? ", through the host" : "");
		p.probeMs = now;
	}
}

// What the game sent to another player's address: straight to it, else through the host
void SendData(Peer &via, uint32_t src, uint32_t dst, uint16_t sport, uint16_t dport, const void *d, size_t n)
{
	Out o;
	Begin(o, M_DATA);
	o.U32(src);
	o.U32(dst);
	o.U16(sport);
	o.U16(dport);
	o.Put(d, n);
	Seal(o);
	SendVia(via, via.paths[(size_t)via.best], o);
}

// To the game's socket on that port (else its last one): the sender's virtual address in front (netsocket_pc.cpp reads
// it back)
void Deliver(uint32_t vip, uint16_t vport, uint16_t toPort, const uint8_t *d, size_t n)
{
	int fd = -1;
	for (const State::GameSocket &g : S.sockets)
		if (g.port == toPort || fd < 0)
			fd = g.myFd;
	if (fd < 0)
		return;
	uint8_t head[8] = { (uint8_t)(vip >> 24), (uint8_t)(vip >> 16), (uint8_t)(vip >> 8), (uint8_t)vip,
	                    (uint8_t)(vport >> 8), (uint8_t)vport, 0, 0 };
	iovec iov[2] = { { head, sizeof(head) }, { (void *)d, n } };
	msghdr m = {};
	m.msg_iov = iov;
	m.msg_iovlen = 2;
	sendmsg(fd, &m, MSG_DONTWAIT);
}

bool AddProbe(const Addr &a, uint8_t kind, uint32_t now, uint32_t forMs, uint32_t every)
{
	if (!a.Valid() || (a.v6 && S.family != AF_INET6))
		return false;
	int fromDht = 0;
	for (Probe &p : S.probes)
	{
		if (p.a == a)
		{
			if ((int32_t)(now + forMs - p.untilMs) > 0)
				p.untilMs = now + forMs;
			p.every = std::min(p.every, every);
			return true;
		}
		fromDht += p.kind == C_DHT;
	}
	if (S.probes.size() >= 64 || (kind == C_DHT && fromDht >= 16))
		return false;
	S.probes.push_back({a, kind, now + forMs, 0, every});
	return true;
}

// ---- this device's addresses ----

void GatherLocal(uint32_t now)
{
	std::vector<Cand> out;
	if (!S.noLan)
	{
		ifaddrs *list = NULL;
		if (getifaddrs(&list) == 0)
		{
			int n4 = 0, n6 = 0;
			for (ifaddrs *i = list; i; i = i->ifa_next)
			{
				if (!i->ifa_addr || !(i->ifa_flags & IFF_UP) || (i->ifa_flags & IFF_LOOPBACK))
					continue;
				Addr a = Addr::From(i->ifa_addr);
				a.port = S.port;
				if (i->ifa_addr->sa_family == AF_INET && n4 < 3 && (a.V4() >> 16) != 0xA9FE)
					out.push_back({a, C_LAN}), n4++;
				else if (i->ifa_addr->sa_family == AF_INET6 && S.family == AF_INET6 && a.GlobalV6() && n6 < 3)
					out.push_back({a, C_V6}), n6++;
			}
			freeifaddrs(list);
		}
	}
	auto add = [&](const Addr &a, uint8_t kind) {
		if (!a.Valid())
			return;
		for (const Cand &c : out)
			if (c.a == a)
				return;
		out.insert(out.begin(), Cand{a, kind});	// the internet's first: invites keep the first few
	};
	add(S.srv.seen, C_SEEN);	// 2026-10-31: as the community server sees it (when STUN's servers don't answer)
	add(S.seen, C_SEEN);
	add(S.publicV4, C_PUBLIC);
	add(S.router, C_ROUTER);
	S.local = out;
	S.localMs = now;
}

// The router (NAT-PMP / PCP / UPnP through mDNSResponder): this socket's port opened to the internet
dispatch_queue_t RouterQueue()
{
	static dispatch_queue_t q = dispatch_queue_create("macport.p2p.router", DISPATCH_QUEUE_SERIAL);
	return q;
}

void RouterReply(DNSServiceRef, DNSServiceFlags, uint32_t, DNSServiceErrorType err, uint32_t ext, DNSServiceProtocol, uint16_t,
                 uint16_t extPort, uint32_t ttl, void *)
{
	Addr a;
	memcpy(a.ip, &ext, 4);
	a.port = ntohs(extPort);
	const bool ok = !err && a.V4() && a.port && !a.PrivateV4();
	Lock();
	S.router = ok ? a : Addr();
	GatherLocal(Now());
	Unlock();
	P2PLOG("router: %s (error %d, ttl %u)\n", ok ? ("a port is open: " + a.Str()).c_str() :
	       "no port (UPnP / NAT-PMP off, or another NAT in front)", err, ttl);
}

void RouterStart(void *portPtr)
{
	const uint16_t port = (uint16_t)(uintptr_t)portPtr;
	static DNSServiceRef s_ref;
	if (s_ref)	// a new socket's port (2026-10-31): the old mapping goes
		DNSServiceRefDeallocate(s_ref);
	s_ref = NULL;
	if (DNSServiceNATPortMappingCreate(&s_ref, 0, 0, kDNSServiceProtocol_UDP, htons(port), htons(port), 0, RouterReply, NULL) ==
	    kDNSServiceErr_NoError)
		DNSServiceSetDispatchQueue(s_ref, RouterQueue());
}

// The same network: a host's Bonjour advert (online.mm) carries its invite, its LAN addresses with it. A joiner with
// only the code finds a host behind the same router this way: the DHT gives that router's public address, which most
// routers don't loop back to their own network.
void BonjourResolved(DNSServiceRef ref, DNSServiceFlags, uint32_t, DNSServiceErrorType err, const char *, const char *, uint16_t,
                     uint16_t txtLen, const unsigned char *txt, void *)
{
	uint8_t len = 0;
	const void *inv = err ? NULL : TXTRecordGetValuePtr(txtLen, txt, "inv", &len);
	if (inv)
	{
		const std::string invite((const char *)inv, len);
		std::string code;
		std::vector<Cand> addrs;
		Lock();
		if (S.role == R_MEMBER && (S.join == J_LOOKING || S.join == J_CONNECTING) && ParseTarget(invite.c_str(), &code, &addrs) && code == S.code)
		{
			const uint32_t now = Now();
			for (const Cand &c : addrs)
				AddProbe(c.a, c.kind, now, 30000, 300);
			if (!addrs.empty() && !S.hostAddrs)
				JoinNote(now, "the host is on this network (Bonjour): %zu address%s", addrs.size(), addrs.size() == 1 ? "" : "es");
			S.hostAddrs |= !addrs.empty();
		}
		Unlock();
	}
	DNSServiceRefDeallocate(ref);
}

void BonjourFound(DNSServiceRef, DNSServiceFlags flags, uint32_t iface, DNSServiceErrorType err, const char *name, const char *type,
                  const char *domain, void *)
{
	DNSServiceRef resolve = NULL;
	if (!err && (flags & kDNSServiceFlagsAdd) &&
	    DNSServiceResolve(&resolve, 0, iface, name, type, domain, BonjourResolved, NULL) == kDNSServiceErr_NoError)
		DNSServiceSetDispatchQueue(resolve, RouterQueue());
}

DNSServiceRef s_browse;
void BonjourBrowse(void *on)
{
	if (on && !s_browse)
	{
		if (DNSServiceBrowse(&s_browse, 0, kDNSServiceInterfaceIndexAny, "_gtavmp._udp", NULL, BonjourFound, NULL) == kDNSServiceErr_NoError)
			DNSServiceSetDispatchQueue(s_browse, RouterQueue());
		else
			s_browse = NULL;
	}
	else if (!on && s_browse)
	{
		DNSServiceRefDeallocate(s_browse);
		s_browse = NULL;
	}
}

// STUN (RFC 5389): a binding request; the answer says where it came from
void StunSend(Stun &st, uint32_t now)
{
	if (!st.tries)
		arc4random_buf(st.tx, sizeof(st.tx));
	uint8_t m[20] = { 0x00, 0x01, 0x00, 0x00, 0x21, 0x12, 0xA4, 0x42 };
	memcpy(m + 8, st.tx, sizeof(st.tx));
	SendRaw(st.server, m, sizeof(m));
	st.sentMs = now;
	st.tries++;
}

void StunTick(uint32_t now)
{
	for (Stun &st : S.stun)
	{
		if (st.gotMs && !Since(st.gotMs, now, 60000))
			continue;	// an answer this minute
		if (!st.roundMs || (st.tries >= 5 && Since(st.roundMs, now, 60000)))
		{
			st.roundMs = now;	// five tries a second apart, again a minute later
			st.tries = 0;
		}
		if (st.tries < 5 && Since(st.sentMs, now, 1000))
			StunSend(st, now);
	}
}

void NoteStun(uint32_t now)
{
	Addr pub;
	bool sym = false, v6 = false;
	for (const Stun &st : S.stun)
	{
		if (!st.gotMs || Since(st.gotMs, now, 150000))
			continue;
		if (st.mapped.v6)
			v6 = true;
		else if (!pub.Valid())
			pub = st.mapped;
		else if (st.mapped != pub)
			sym = true;	// another port for another server: the NAT maps per destination (a strict one)
	}
	if (pub == S.publicV4 && sym == S.symmetric && v6 == S.v6Works)
		return;
	S.publicV4 = pub;
	S.symmetric = sym;
	S.v6Works = v6;
	P2PLOG("internet: public address %s%s%s\n", pub.Valid() ? pub.Str().c_str() : "unknown",
	       sym ? " (a strict NAT: it changes with each destination)" : "", v6 ? ", IPv6 works" : "");
	GatherLocal(now);
}

void OnStun(const uint8_t *p, size_t n, uint32_t now)
{
	for (Stun &st : S.stun)
	{
		if (memcmp(p + 8, st.tx, sizeof(st.tx)))
			continue;
		// XOR-MAPPED-ADDRESS (0x0020), else MAPPED-ADDRESS (0x0001)
		const size_t len = std::min(n, (size_t)20 + (size_t)(p[2] << 8 | p[3]));
		Addr mapped;
		for (size_t at = 20; at + 4 <= len;)
		{
			const uint16_t type = (uint16_t)(p[at] << 8 | p[at + 1]), alen = (uint16_t)(p[at + 2] << 8 | p[at + 3]);
			const uint8_t *v = p + at + 4;
			if (at + 4 + alen > len)
				break;
			if ((type == 0x0020 || type == 0x0001) && alen >= 8)
			{
				const bool x = type == 0x0020;
				Addr a;
				a.v6 = v[1] == 0x02;
				if (a.v6 && alen < 20)
					break;
				a.port = (uint16_t)((v[2] << 8 | v[3]) ^ (x ? 0x2112 : 0));
				for (int i = 0; i < (a.v6 ? 16 : 4); i++)
					a.ip[i] = v[4 + i] ^ (x ? p[4 + i] : 0);	// the cookie, then the transaction id
				mapped = a;
				if (x)
					break;
			}
			at += 4 + (size_t)((alen + 3) & ~3);
		}
		if (mapped.Valid())
		{
			st.mapped = mapped;
			st.gotMs = now;
			NoteStun(now);
		}
		return;
	}
}

// ---- a community server (2026-10-31; tools/online_server/gtav_online_server.py) ----

void OnOverlay(const Addr &from, const uint8_t *to6, const uint8_t *p, size_t n, uint32_t now, bool viaServer);	// below
Peer *ByNode(uint64_t node);
std::string CodeFrom(const char *s, size_t len);

// "host", "host:port", "[IPv6]:port" or a bare IPv6 address; port 7788 when none
bool SplitSpec(const std::string &spec, std::string *host, std::string *port)
{
	size_t b = spec.find_first_not_of(" \t"), e = spec.find_last_not_of(" \t");
	if (b == std::string::npos)
		return false;
	const std::string s = spec.substr(b, e - b + 1);
	*port = std::to_string(kServerPort);
	if (s[0] == '[')
	{
		const size_t close = s.find(']');
		if (close == std::string::npos)
			return false;
		*host = s.substr(1, close - 1);
		if (close + 2 < s.size() && s[close + 1] == ':')
			*port = s.substr(close + 2);
	}
	else if (std::count(s.begin(), s.end(), ':') == 1)
	{
		*host = s.substr(0, s.find(':'));
		*port = s.substr(s.find(':') + 1);
	}
	else
		*host = s;
	const int n = atoi(port->c_str());
	return !host->empty() && n > 0 && n < 65536;
}

// Off the lock (a DNS lookup may take seconds): IPv4 first, which every network has
void ResolveServer(std::string spec)
{
	std::string host, port;
	Addr v4, v6;
	if (SplitSpec(spec, &host, &port))
	{
		addrinfo hints = {};
		hints.ai_socktype = SOCK_DGRAM;
		addrinfo *res = NULL;
		if (getaddrinfo(host.c_str(), port.c_str(), &hints, &res) == 0)
		{
			for (addrinfo *a = res; a; a = a->ai_next)
			{
				const Addr x = Addr::From(a->ai_addr);
				if (x.Valid() && !x.v6 && !v4.Valid())
					v4 = x;
				else if (x.Valid() && x.v6 && !v6.Valid())
					v6 = x;
			}
			freeaddrinfo(res);
		}
	}
	Lock();
	if (S.srv.spec == spec)
	{
		const Addr found = v4.Valid() ? v4 : S.family == AF_INET6 ? v6 : Addr();
		S.srv.resolving = false;
		S.srv.resolveMs = Now();
		if (found != S.srv.a)
		{
			S.srv.a = found;
			S.srv.tries = 0;
			S.srv.helloMs = 0;
			S.srv.state = found.Valid() ? SS_ASKING : SS_NO_ADDRESS;
			P2PLOG("server %s: %s\n", spec.c_str(), found.Valid() ? ("at " + found.Str()).c_str() : "no such address");
		}
		else if (!found.Valid() && S.srv.state != SS_NO_ADDRESS)
		{
			S.srv.state = SS_NO_ADDRESS;
			P2PLOG("server %s: no such address\n", spec.c_str());
		}
	}
	Unlock();
}

void ServerHeader(Out &o, uint8_t type)
{
	o.n = 0;
	o.U8(kServerMagic);
	o.U8(type);
	o.U8(kServerVersion);
}

// 2026-11-03: this player's id on the server in use, 8 bytes: SHA-256 of the device's own secret (profile.json, never
// sent) and the server's code (its own session's, which it keeps across restarts; its address when it has none).
// Another server sees another id, and other players can't work it out to be taken for this one.
void PlayerId(uint8_t out[8])
{
	if (!S.srv.hasDevSecret)
	{
		compat_OnlineDeviceSecret(S.srv.devSecret);	// online.mm's lock under this one: its order
		S.srv.hasDevSecret = true;
	}
	std::string k = "gtavmp-player-id|";
	k.append((const char *)S.srv.devSecret, sizeof(S.srv.devSecret));
	k += !S.srv.room.empty() ? "|room|" + S.srv.room : "|addr|" + ServerAddr().Str();
	uint8_t h[CC_SHA256_DIGEST_LENGTH];
	CC_SHA256(k.data(), (CC_LONG)k.size(), h);
	memcpy(out, h, 8);
}
std::string PlayerIdText()
{
	uint8_t pid[8];
	PlayerId(pid);
	char hex[17];
	for (int i = 0; i < 8; i++)
		snprintf(hex + 2 * i, 3, "%02x", pid[i]);
	return std::string(hex, 12);	// as the server's operator sees it
}

// Registers this device (every 10 s: also keeps the NAT's way to the server open): in a session with its network id,
// a host under the DHT's name for its session (and, listed, its code, name and players for the server's list)
void ServerHello(uint32_t now)
{
	const Addr to = ServerAddr();
	if (!to.Valid())
		return;
	if (S.srv.cookieFrom != to)
	{
		S.srv.hasCookie = false;
		S.srv.cookieFrom = to;
	}
	static const uint8_t zeros[20] = {};
	Out o;
	ServerHeader(o, SV_HELLO);
	o.Put(S.srv.hasCookie ? S.srv.cookie : zeros, 16);
	o.U64(S.node);
	o.Put(S.srv.secret, 16);
	S.srv.sentNet = S.role != R_NONE ? S.netId : 0;
	o.U32(S.srv.sentNet);
	o.U32(now);
	// batch 157 (2026-11-19, a tester: a password session listed without its lock): listed only with a listing worked out
	// for the code it hosts now
	const bool hosting = S.role == R_HOST, listed = hosting && S.srv.listed && S.code.size() == 12 && S.srv.listCode == S.code;
	const bool signedHello = !S.srv.password.empty() && S.srv.hasCookie;	// 2026-11-12: the join password's proof at the end
	o.U8((hosting ? 1 : 0) | (listed ? 2 : 0) | 4 | (signedHello ? 8 : 0));	// 4 (2026-11-03): the player's id follows the listing
	o.Put(hosting ? S.hash[L_HOST] : zeros, 20);
	const size_t n = std::min<size_t>(S.local.size(), 8);
	o.U8((uint8_t)n);
	for (size_t i = 0; i < n; i++)
		PutCand(o, S.local[i].a, S.local[i].kind);
	auto text = [&](const std::string &s, size_t max) {
		const size_t len = std::min(s.size(), max);
		o.U8((uint8_t)len);
		o.Put(s.data(), len);
	};
	if (listed)
	{
		text(S.code, 12);
		text(S.name, 31);
		o.U8((uint8_t)std::min(std::max(S.srv.listPlayers, 1), 255));
		o.U8(32);	// the sandbox's sessions: 32 players at most
		text(S.srv.build, 16);
		text(S.srv.mods, 24);
		text(S.srv.note, 60);	// 2026-11-01: "Password needed" (online.mm), else nothing
	}
	// 2026-11-03: the player's id on this server (servers before then stop reading at the listing) and, in the server's
	// own session, the player's name: what its operator lists, kicks and bans by
	uint8_t pid[8];
	PlayerId(pid);
	o.Put(pid, 8);
	text(S.role != R_NONE && !S.srv.room.empty() && S.code == S.srv.room ? std::string(S.name) : std::string(), 31);
	if (signedHello)
	{
		// 2026-11-12 (a server operator: "an optional join password for servers"): proof of the join password, never the
		// password: HMAC-SHA256 with it over "gtavmp-server|", the cookie this hello carries and the node, 16 bytes
		// (gtav_online_server.py password_proof). Servers before then stop reading at the name.
		uint8_t msg[14 + 16 + 8], mac[CC_SHA256_DIGEST_LENGTH];
		memcpy(msg, "gtavmp-server|", 14);
		memcpy(msg + 14, S.srv.cookie, 16);
		for (int i = 0; i < 8; i++)
			msg[30 + i] = (uint8_t)(S.node >> (56 - 8 * i));	// big-endian, as the hello carries it
		CCHmac(kCCHmacAlgSHA256, S.srv.password.data(), S.srv.password.size(), msg, sizeof(msg), mac);
		o.Put(mac, 16);
	}
	while (o.n < kServerHello)
		o.U8(0);
	SendRaw(to, o.b, o.n);
	S.srv.helloMs = now;
	if (S.srv.state != SS_REGISTERED && !S.srv.tries++)
		S.srv.askMs = now;
}

void ServerBye()
{
	if (!ServerAddr().Valid() || S.srv.state != SS_REGISTERED)
		return;
	Out o;
	ServerHeader(o, SV_BYE);
	o.U64(S.node);
	SendRaw(ServerAddr(), o.b, o.n);
}

// A joiner: where the session's host is (the server answers, and tells the host where this device is)
void ServerLookup(uint32_t now)
{
	Out o;
	ServerHeader(o, SV_LOOKUP);
	o.Put(S.srv.cookie, 16);
	o.Put(S.hash[L_HOST], 20);
	SendRaw(ServerAddr(), o.b, o.n);
	S.srv.lookupMs = now;
}

void ServerList(uint16_t offset, uint32_t now)
{
	Out o;
	ServerHeader(o, SV_LIST);
	o.Put(S.srv.cookie, 16);
	o.U16(offset);
	SendRaw(ServerAddr(), o.b, o.n);
	if (!offset)
		S.srv.listMs = now;
}

// The player's choices (online.mm), given under their own lock
void TakePending(uint32_t now)
{
	os_unfair_lock_lock(&s_pending.lock);
	const bool changed = s_pending.changed;
	const std::string spec = s_pending.spec, mods = s_pending.mods, build = s_pending.build, note = s_pending.note;
	const std::string password = s_pending.password, listCode = s_pending.listCode;
	const bool listed = s_pending.listed;
	const int players = s_pending.players;
	s_pending.changed = false;
	os_unfair_lock_unlock(&s_pending.lock);
	if (!changed)
		return;
	const bool listing = listed != S.srv.listed || players != S.srv.listPlayers || mods != S.srv.mods || build != S.srv.build || note != S.srv.note ||
	                     listCode != S.srv.listCode;
	S.srv.listed = listed;
	S.srv.listCode = listCode;
	S.srv.listPlayers = players;
	S.srv.mods = mods;
	S.srv.build = build;
	S.srv.note = note;
	const bool newPassword = password != S.srv.password;	// 2026-11-12: the server hears the new one at once
	S.srv.password = password;
	if (newPassword && spec == S.srv.spec && !spec.empty())
	{
		if (S.srv.state == SS_PASSWORD)
		{
			S.srv.state = SS_ASKING;
			S.srv.tries = 0;
		}
		S.srv.helloMs = 0;
	}
	if (spec != S.srv.spec)
	{
		if (!S.srv.session.Valid())
			ServerBye();	// leaving the old one
		S.srv.spec = spec;
		S.srv.a = Addr();
		S.srv.state = spec.empty() ? SS_NONE : SS_RESOLVING;
		S.srv.resolveMs = 0;
		S.srv.tries = 0;
		S.srv.rtt = -1;
		S.srv.name.clear();
		S.srv.list.clear();
		S.srv.seen = Addr();
		S.srv.inSession = false;
		S.srv.weapons = -1;	// batch 153
		P2PLOG("server: %s\n", spec.empty() ? "none" : spec.c_str());
	}
	else if (listing && S.role == R_HOST)
		S.srv.helloMs = 0;	// the listing changed: the server hears it now
	(void)now;
}

void ServerTick(uint32_t now)
{
	TakePending(now);
	if (S.srv.spec.empty() && !S.srv.session.Valid())
		return;
	const bool wanted = S.role != R_NONE || (S.srv.listWantMs && !Since(S.srv.listWantMs, now, 6000));
	if (wanted && !S.srv.spec.empty() && !S.srv.resolving && Since(S.srv.resolveMs, now, S.srv.a.Valid() ? 600000 : 15000))
	{
		S.srv.resolving = true;
		if (!S.srv.a.Valid() && S.srv.state != SS_NO_ADDRESS)
			S.srv.state = SS_RESOLVING;
		std::thread(ResolveServer, S.srv.spec).detach();
	}
	if (!wanted || !ServerAddr().Valid())
		return;
	if (S.srv.state == SS_RESOLVING)
		S.srv.state = SS_ASKING;	// an invite's server: nothing to look up
	if (S.srv.state == SS_REGISTERED && Since(S.srv.welcomeMs, now, 35000))
	{
		S.srv.state = SS_UNREACHABLE;
		S.srv.tries = 0;
		P2PLOG("server %s: no answer for 35 s\n", ServerAddr().Str().c_str());
	}
	else if (S.srv.state == SS_ASKING && S.srv.tries >= 5 && Since(S.srv.askMs, now, 5000))
	{
		S.srv.state = SS_UNREACHABLE;
		P2PLOG("server %s: no answer\n", ServerAddr().Str().c_str());
	}
	const uint32_t net = S.role != R_NONE ? S.netId : 0;
	if (S.srv.state == SS_REGISTERED && S.srv.sentNet != net)
		S.srv.helloMs = 0;	// a session began or ended: registered again with its network id at once
	if (Since(S.srv.helloMs, now, S.srv.state == SS_REGISTERED ? 10000 : S.srv.tries < 5 ? 1000 : 10000))
		ServerHello(now);
	// a joiner: where the host is, every second until the server knows (every 2 s while the host can't be reached)
	if (S.role == R_MEMBER && ServerUsable() && S.join != J_FAILED)
	{
		const Peer *hub = Hub();
		const bool need = ((S.join == J_LOOKING || S.join == J_CONNECTING) && !S.srv.found) || (hub && hub->best < 0);
		if (need && Since(S.srv.lookupMs, now, S.srv.found ? 2000 : 1000))
			ServerLookup(now);
	}
	if (S.srv.listWantMs && !Since(S.srv.listWantMs, now, 6000) && S.srv.state == SS_REGISTERED && Since(S.srv.listMs, now, 3000))
		ServerList(0, now);
}

// A player the server named (the host for a joiner, a joiner for the host): its addresses and the way through the server
Peer *ServerPeer(uint64_t node, const Cand &seen, const std::vector<Cand> &cands, uint32_t now)
{
	if (!node || node == S.node)
		return NULL;
	Peer *p = ByNode(node);
	if (!p)
	{
		if (S.peers.size() >= 48)
			return NULL;
		S.peers.emplace_back();
		p = &S.peers.back();
		p->node = node;
		p->addedMs = now;
	}
	p->probeMs = now;
	AddPath(*p, ServerAddr(), C_SERVER);
	AddPath(*p, seen.a, C_SEEN);
	for (const Cand &c : cands)
		if (c.kind != C_SERVER)
			AddPath(*p, c.a, c.kind);
	for (Path &x : p->paths)
		if (!x.ackMs)
			x.sentMs = 0;	// hellos on all of them at once
	return p;
}

void Fail(const std::string &why);	// below
void Leave(uint32_t now);

// 2026-11-03: a server's operator's word, as the player reads it: kind 1 a kick (out of its session for some minutes),
// 2 a ban (the server turns this device away), minutes 0 for good
std::string RemovalText(int kind, unsigned minutes, const std::string &why)
{
	const std::string server = S.srv.name.empty() ? "the server" : "the server \"" + S.srv.name + "\"";
	const std::string span = !minutes ? "for good" : minutes < 120 ? "for " + std::to_string(minutes) + " min" :
	                         minutes < 2880 ? "for " + std::to_string((minutes + 59) / 60) + " h" : "for " + std::to_string((minutes + 1439) / 1440) + " days";
	std::string s = kind == 2 ? "The operator of " + server + " banned you " + span : "The operator of " + server + " took you out of its session " + span;
	if (!why.empty())
		s += ": " + why;
	return s;
}

// The operator took this device out of the server's session: the game leaves it and says why (macport_online.cpp's
// "notice"), doesn't go back in on its own (lastRoom), and joining it again fails until then (compat_P2pJoin); the
// server turns this device away for that long too
void RemovedFromSession(int kind, unsigned minutes, const std::string &why, uint32_t now)
{
	const std::string text = RemovalText(kind, minutes, why);
	P2PLOG("%s\n", text.c_str());
	JoinNote(now, "%s", text.c_str());
	S.removedRoom = S.code;
	S.removedText = text;
	S.removedForGood = !minutes;
	S.removedUntilMs = minutes ? now + std::min(minutes, 1440u) * 60000u : 0;
	S.lastRoom.clear();
	online_command("leave");	// online.mm's lock under this one: its order
	online_command(("notice " + text).c_str());
	Leave(now);
}

void OnServer(const uint8_t *p, size_t n, uint32_t now)
{
	if (n < 3 || p[2] != kServerVersion)
		return;
	In in(p + 3, p + n);
	auto readCands = [&](std::vector<Cand> &out) {
		for (int i = 0, c = in.U8(); i < c && in.ok; i++)
		{
			Cand cand;
			if (GetCand(in, &cand) && out.size() < 12)
				out.push_back(cand);
		}
	};
	auto readText = [&]() {
		const uint8_t len = in.U8();
		const uint8_t *s = in.Take(len);
		std::string t;
		for (uint8_t i = 0; s && i < len; i++)
			t += s[i] >= 32 && s[i] != 127 ? (char)s[i] : '?';
		return p2p_whole_utf8(t);	// 2026-11-09: servers before today cut a long Chinese name inside a character
	};
	switch (p[1])
	{
	case SV_WELCOME:
	{
		const uint8_t status = in.U8();
		const uint32_t ts = in.U32();
		const uint8_t *cookie = in.Take(16);
		Cand seen;
		GetCand(in, &seen);
		const uint16_t sessions = in.U16(), players = in.U16();
		const std::string name = readText();
		if (!in.ok)
			return;
		std::string room = readText();	// 2026-11-01: the server's own session (older servers end at the name)
		if (!in.ok || CodeFrom(room.c_str(), room.size()) != room)
			room.clear();
		// batch 153 (2026-11-13): the weapons its operator allows in its own session, after the code: 'W' and the kinds
		// (game macport_jobs.cpp MWR_* bits). A server before today, or one that leaves them to the hosts, sends none.
		long long weapons = -1;
		if (status == 1)
		{
			In more = in;
			const uint8_t tag = more.U8();
			const uint32_t allowed = more.U32();
			if (more.ok && tag == 'W')
				weapons = allowed & 0x7ff;
		}
		S.srv.room = room;
		memcpy(S.srv.cookie, cookie, 16);
		S.srv.hasCookie = true;
		S.srv.cookieFrom = ServerAddr();
		S.srv.welcomeMs = now;
		S.srv.sessions = sessions;
		S.srv.players = players;
		S.srv.name = name;
		const int rtt = (int)(now - ts);
		if (rtt >= 0 && rtt < 10000)
			S.srv.rtt = S.srv.rtt < 0 ? rtt : (S.srv.rtt * 3 + rtt) / 4;
		if (status == 0)	// the cookie only: the hello again with it, at once
		{
			if (S.srv.tries < 20)
				ServerHello(now);
			return;
		}
		if (status == 3 || status == 4)	// 2026-11-03: banned (3) or kicked (4) by the server's operator: minutes left (0 for good), why
		{
			const uint16_t minutes = in.U16();
			const std::string why = readText();
			const bool news = S.srv.state != SS_BANNED;
			S.srv.state = SS_BANNED;
			S.srv.banKind = status == 4 ? 1 : 2;
			S.srv.banMinutes = in.ok ? minutes : 0;
			S.srv.banWhy = in.ok ? why : "";
			const std::string text = RemovalText(S.srv.banKind, (unsigned)S.srv.banMinutes, S.srv.banWhy);
			if (news)
				P2PLOG("server %s (%s): %s\n", name.c_str(), ServerAddr().Str().c_str(), text.c_str());
			// joining the server's own session: not through the internet either, while its operator says no
			if (S.role == R_MEMBER && !room.empty() && S.code == room && (S.join == J_LOOKING || S.join == J_CONNECTING))
				Fail(text);
			return;
		}
		if (status == 5)	// 2026-11-12: the server has a join password and this hello had none or a wrong one
		{
			const bool news = S.srv.state != SS_PASSWORD;
			S.srv.state = SS_PASSWORD;
			S.srv.inSession = false;
			const std::string text = std::string("The server ") + (name.empty() ? ServerAddr().Str() : "\"" + name + "\"") +
			                         (S.srv.password.empty() ? " has a join password: type it in launcher › Settings › GTA Online › Server Password"
			                                                 : " didn't take this password: its owner may have changed it (launcher › Settings › GTA Online › Server Password)");
			if (news)
				P2PLOG("server %s (%s): %s\n", name.c_str(), ServerAddr().Str().c_str(), S.srv.password.empty() ? "has a join password, none set here" : "a wrong join password");
			// the server's own session is only on the server: no way in without the password
			if (S.role == R_MEMBER && !room.empty() && S.code == room && (S.join == J_LOOKING || S.join == J_CONNECTING))
				Fail(text);
			return;
		}
		if (status != 1)
		{
			if (S.srv.state != SS_REFUSED)
				P2PLOG("server %s (%s): refused this device (full, or too many players from this address)\n", name.c_str(), ServerAddr().Str().c_str());
			S.srv.state = SS_REFUSED;
			return;
		}
		const bool news = S.srv.state != SS_REGISTERED || S.srv.inSession != (S.srv.sentNet != 0);
		S.srv.state = SS_REGISTERED;
		S.srv.tries = 0;
		S.srv.banMinutes = -1;
		S.srv.banWhy.clear();
		if (weapons != S.srv.weapons)	// batch 153
			P2PLOG("server \"%s\": weapons in its own session: %s (0x%03llx)\n", name.c_str(), weapons < 0 ? "the hosts decide" : "its operator's",
			       weapons < 0 ? 0x7ffull : (unsigned long long)weapons);
		S.srv.weapons = weapons;
		S.srv.inSession = S.srv.sentNet != 0 && S.srv.sentNet == (S.role != R_NONE ? S.netId : 0);
		if (seen.a.Valid() && seen.a != S.srv.seen && !seen.a.v6 && !seen.a.PrivateV4())
		{
			S.srv.seen = seen.a;
			GatherLocal(now);
		}
		if (news)
		{
			P2PLOG("server \"%s\" (%s): registered%s, %d ms, %u public session%s, %u player%s\n", name.c_str(), ServerAddr().Str().c_str(),
			       S.srv.inSession ? (S.role == R_HOST ? " as this session's host" : " for this session") : "", S.srv.rtt,
			       sessions, sessions == 1 ? "" : "s", players, players == 1 ? "" : "s");
			if (S.srv.inSession && S.role == R_MEMBER && (S.join == J_LOOKING || S.join == J_CONNECTING))
			{
				JoinNote(now, "connected to the server \"%s\" (%d ms): asking it where the host is", name.c_str(), S.srv.rtt);
				if (!S.srv.found)
					ServerLookup(now);	// at once, not at the next tick
			}
		}
		break;
	}
	case SV_FOUND:
	{
		const uint8_t *hash = in.Take(20);
		const uint64_t node = in.U64();
		if (!in.ok || S.role != R_MEMBER || memcmp(hash, S.hash[L_HOST], 20))
			return;
		if (!node)
		{
			// 2026-11-01: the server's own session with nobody hosting it, and this device is the next player in line
			const uint8_t yours = in.U8();
			if (in.ok && yours == 1 && S.code == S.srv.room && (S.join == J_LOOKING || S.join == J_CONNECTING) && !S.srv.found)
			{
				S.join = J_HOST_IT;
				S.roomHost = S.code;
				JoinNote(now, "nobody hosts the server's session %s: the server \"%s\" named this device its host", p2p_pretty_code(S.code).c_str(), S.srv.name.c_str());
				P2PLOG("server's session %s: nobody hosts it, this device is next: hosting it\n", p2p_pretty_code(S.code).c_str());
				return;
			}
			if (!S.srv.missNoted && !S.srv.found)
				JoinNote(now, "the server \"%s\" has no session %s yet: looking on the internet too", S.srv.name.c_str(), p2p_pretty_code(S.code).c_str());
			S.srv.missNoted = true;
			return;
		}
		Cand seen;
		GetCand(in, &seen);
		std::vector<Cand> cands;
		readCands(cands);
		if (!in.ok)
			return;
		Peer *h = ServerPeer(node, seen, cands, now);
		if (!h)
			return;
		h->hub = true;
		if (!S.srv.found)
			JoinNote(now, "the server knows the host: trying its %zu address%s and the server's relay", cands.size() + 1, cands.empty() ? "" : "es");
		S.srv.found = true;
		S.hostAddrs = true;
		break;
	}
	case SV_REMOVED:	// 2026-11-03: the server's operator took a player out of this session: this device, or another
	{
		// this device's cookies from the server (this minute's, the last): only the server knows them
		const uint8_t *proof = in.Take(16), *proof2 = in.Take(16);
		const uint64_t node = in.U64();
		const uint8_t kind = in.U8();		// 1 a kick, 2 a ban
		const uint16_t minutes = in.U16();	// 0: for good
		const std::string why = readText();
		if (!in.ok || S.role == R_NONE || !S.srv.hasCookie || (memcmp(proof, S.srv.cookie, 16) && memcmp(proof2, S.srv.cookie, 16)))
			return;
		if (node == S.node)
			RemovedFromSession(kind, minutes, why, now);
		else if (std::find(S.blocked.begin(), S.blocked.end(), node) == S.blocked.end())
		{
			// nothing more to or from that player, so every game in the session drops it (8 s without packets) even
			// when its own game is older or doesn't leave
			S.blocked.push_back(node);
			if (Peer *gone = ByNode(node))
			{
				P2PLOG("server \"%s\": its operator took %s out of the session\n", S.srv.name.c_str(), gone->name);
				if (gone->hub && S.join != J_READY && S.join != J_NONE)
					Fail("The server's operator took the session's host out of it.");
				S.peers.erase(S.peers.begin() + (gone - &S.peers[0]));
			}
		}
		break;
	}
	case SV_PEER:	// the host: a player is joining through the server
	{
		const uint64_t node = in.U64();
		Cand seen;
		GetCand(in, &seen);
		std::vector<Cand> cands;
		readCands(cands);
		if (!in.ok || S.role != R_HOST)
			return;
		if (ServerPeer(node, seen, cands, now))
			P2PLOG("server: a player is joining from %s; trying its addresses and the server's relay\n", seen.a.Str().c_str());
		break;
	}
	case SV_RELAYED:	// another player's packet through the server (its own header names and seals the sender)
	{
		in.U64();
		if (in.ok && (size_t)(in.e - in.p) >= kHead + kMac && in.p[0] == kMagic)
			OnOverlay(ServerAddr(), NULL, in.p, (size_t)(in.e - in.p), now, true);
		break;
	}
	case SV_LISTED:
	{
		const uint16_t total = in.U16(), offset = in.U16();
		const uint8_t count = in.U8();
		if (!in.ok)
			return;
		if (!offset)
			S.srv.listNext.clear();
		for (int i = 0; i < count && in.ok; i++)
		{
			P2pListed l;
			l.code = readText();
			l.name = readText();
			l.players = in.U8();
			l.maxPlayers = in.U8();
			l.build = readText();
			l.mods = readText();
			l.note = readText();
			l.minutes = in.U16();
			if (in.ok && l.code.size() == 12 && CodeFrom(l.code.c_str(), l.code.size()) == l.code)
				S.srv.listNext.push_back(l);
		}
		if (in.ok && count && offset + count < total && S.srv.listNext.size() < 200)
			ServerList((uint16_t)(offset + count), now);
		else
			S.srv.list.swap(S.srv.listNext);
		break;
	}
	}
}

// ---- the DHT (BitTorrent's Mainline DHT, BEP 5; read-only, BEP 43) ----

// bencode: the end of the value at p, NULL if malformed
const uint8_t *BSkip(const uint8_t *p, const uint8_t *e, int depth = 0)
{
	if (p >= e || depth > 16)
		return NULL;
	if (*p == 'i')
	{
		while (++p < e && *p != 'e') {}
		return p < e ? p + 1 : NULL;
	}
	if (*p == 'l' || *p == 'd')
	{
		for (p++; p && p < e && *p != 'e';)
			p = BSkip(p, e, depth + 1);
		return p && p < e ? p + 1 : NULL;
	}
	size_t len = 0;
	while (p < e && *p >= '0' && *p <= '9')
	{
		len = len * 10 + (size_t)(*p++ - '0');
		if (len > 65536)
			return NULL;
	}
	if (p >= e || *p != ':' || (size_t)(e - p - 1) < len)
		return NULL;
	return p + 1 + len;
}

bool BStr(const uint8_t *p, const uint8_t *e, const uint8_t **s, size_t *n)
{
	const uint8_t *end = p && p < e && *p >= '0' && *p <= '9' ? BSkip(p, e) : NULL;
	if (!end)
		return false;
	while (*p != ':')
		p++;
	*s = p + 1;
	*n = (size_t)(end - p - 1);
	return true;
}

// In the dictionary at p: the value of key
const uint8_t *BGet(const uint8_t *p, const uint8_t *e, const char *key)
{
	if (!p || p >= e || *p != 'd')
		return NULL;
	const size_t klen = strlen(key);
	for (p++; p && p < e && *p != 'e';)
	{
		const uint8_t *k;
		size_t kn;
		if (!BStr(p, e, &k, &kn))
			return NULL;
		const uint8_t *v = k + kn;
		if (kn == klen && !memcmp(k, key, klen))
			return v;
		p = BSkip(v, e);
	}
	return NULL;
}

// BEP 42: an honest node's id starts with a hash (CRC-32C) of its IP address and the id's last byte. Crawlers answer
// any lookup with made-up ids right next to the name, pointing only at each other, and take announcements they never
// give back: a lookup that trusted them ended in 0.3 s among them (2026-10-29). Lookups end, announce and ask among
// nodes whose id fits their address; the others are still asked, as one more source of nodes and addresses.
uint32_t Crc32c(const uint8_t *d, size_t n)
{
	uint32_t crc = 0xFFFFFFFF;
	for (size_t i = 0; i < n; i++)
	{
		crc ^= d[i];
		for (int k = 0; k < 8; k++)
			crc = crc & 1 ? (crc >> 1) ^ 0x82F63B78 : crc >> 1;
	}
	return ~crc;
}

bool SecureId(const uint8_t *id, const Addr &a)
{
	if (a.v6 || a.PrivateV4())
		return false;
	uint8_t ip[4] = { (uint8_t)(a.ip[0] & 0x03), (uint8_t)(a.ip[1] & 0x0F), (uint8_t)(a.ip[2] & 0x3F), a.ip[3] };
	ip[0] |= (uint8_t)((id[19] & 7) << 5);
	const uint32_t crc = Crc32c(ip, 4);
	return id[0] == (uint8_t)(crc >> 24) && id[1] == (uint8_t)(crc >> 16) && (id[2] & 0xF8) == ((crc >> 8) & 0xF8);
}

// A node that answered: the next lookup (any name) starts from it as well as from the routers
void NoteGood(const DhtNode &d, uint32_t now)
{
	for (DhtNode &g : S.good)
		if (g.a == d.a)
		{
			memcpy(g.id, d.id, 20);
			g.seenMs = now;
			return;
		}
	if (S.good.size() >= 96)
		S.good.erase(std::min_element(S.good.begin(), S.good.end(), [](const DhtNode &x, const DhtNode &y) { return (int32_t)(x.seenMs - y.seenMs) < 0; }));
	DhtNode g;
	memcpy(g.id, d.id, 20);
	g.hasId = true;
	g.secure = d.secure;
	g.a = d.a;
	g.seenMs = now;
	S.good.push_back(g);
}

bool Nearer(const DhtNode &x, const DhtNode &y, const uint8_t *t)
{
	if (x.hasId != y.hasId)
		return x.hasId;	// nodes with an id first, the bootstrap routers after
	if (!x.hasId)
		return false;
	for (int i = 0; i < 20; i++)
	{
		const uint8_t dx = x.id[i] ^ t[i], dy = y.id[i] ^ t[i];
		if (dx != dy)
			return dx < dy;
	}
	return false;
}

uint16_t NewTx(int lookup, const Addr &a, bool poll, uint32_t now)
{
	const uint16_t tid = ++S.tid;
	S.txs.push_back({tid, lookup, a, now, poll});
	return tid;
}

void SendGetPeers(int which, const Addr &a, bool poll, uint32_t now)
{
	const uint16_t tid = NewTx(which, a, poll, now);
	std::string m = "d1:ad2:id20:";
	m.append((const char *)S.dhtId, 20);
	m += "9:info_hash20:";
	m.append((const char *)S.lookups[which].target, 20);
	m += "e1:q9:get_peers2:roi1e1:t2:";
	m += (char)(tid >> 8);
	m += (char)tid;
	m += "1:y1:qe";
	SendRaw(a, m.data(), m.size());
}

// "I'm at this hash": the node keeps this socket's address as it saw the packet (implied_port), for about 30 minutes
void SendAnnounce(int which, const DhtNode &d, uint32_t now)
{
	const uint16_t tid = NewTx(-1, d.a, false, now);
	std::string m = "d1:ad2:id20:";
	m.append((const char *)S.dhtId, 20);
	m += "12:implied_porti1e9:info_hash20:";
	m.append((const char *)S.lookups[which].target, 20);
	m += "4:porti" + std::to_string(S.port) + "e5:token" + std::to_string(d.token.size()) + ":" + d.token;
	m += "e1:q13:announce_peer2:roi1e1:t2:";
	m += (char)(tid >> 8);
	m += (char)tid;
	m += "1:y1:qe";
	SendRaw(d.a, m.data(), m.size());
}

void StartLookup(int which, bool announce, uint32_t now)
{
	Lookup &l = S.lookups[which];
	memcpy(l.target, S.hash[which], 20);
	l.running = true;
	l.announce = announce;
	l.startMs = now;
	l.found = 0;
	l.asked = 0;
	l.retried = false;
	l.nodes.clear();
	// the last lookup's nearest, nodes that answered lately (the nearest of them are asked first), the routers
	auto add = [&](const DhtNode &d) {
		for (const DhtNode &k : l.nodes)
			if (k.a == d.a)
				return;
		DhtNode c = d;
		c.state = DN_NEW;
		c.announced = false;
		c.token.clear();
		l.nodes.push_back(c);
	};
	for (const DhtNode &d : l.nearest)
		add(d);
	for (const DhtNode &d : S.good)
		if (!Since(d.seenMs, now, 600000))
			add(d);
	for (const Addr &a : S.boot)
	{
		DhtNode d;
		d.a = a;
		add(d);
	}
}

void FinishLookup(int which, uint32_t now)
{
	Lookup &l = S.lookups[which];
	l.running = false;
	// the nearest that answered, one per IP: many nodes near any name are crawlers that take announcements and never
	// give them back, so a session's address goes to 20 nodes, not BitTorrent's 8
	l.nearest.clear();
	int secure = 0, other = 0;
	for (const DhtNode &d : l.nodes)
	{
		if (d.state != DN_ANSWERED || !d.hasId || (d.secure ? secure >= 16 : other >= 4))
			continue;
		bool sameIp = false;
		for (const DhtNode &n : l.nearest)
			sameIp |= n.a.SameIp(d.a);
		if (sameIp)
			continue;
		l.nearest.push_back(d);
		(d.secure ? secure : other)++;
	}
	if (l.announce)
		for (DhtNode &d : l.nearest)
			if (!d.token.empty() && !d.announced)
				SendAnnounce(which, d, now);
	int answered = 0;
	for (const DhtNode &d : l.nodes)
		answered += d.state == DN_ANSWERED;
	for (const DhtNode &d : l.nearest)
		P2PVLOG("DHT:   nearest %s distance %02x%02x%02x token %zu\n", d.a.Str().c_str(), d.id[0] ^ l.target[0], d.id[1] ^ l.target[1],
		        d.id[2] ^ l.target[2], d.token.size());
	P2PLOG("DHT: %s %s in %.1f s: %d of %zu nodes answered, %d of the nearest %zu honest, %d address%s found\n",
	       which == L_HOST ? "the host's name" : "joiners' name", l.announce ? "announced" : "looked up", (now - l.startMs) / 1000.0, answered,
	       l.nodes.size(), secure, l.nearest.size(), l.found, l.found == 1 ? "" : "es");
	if (S.role == R_MEMBER && S.join == J_LOOKING && which == L_HOST)
		JoinNote(now, "BitTorrent's DHT: %d of %zu nodes answered, %d address%s for the host", answered, l.nodes.size(), l.found, l.found == 1 ? "" : "es");
	l.pollMs = 0;
}

void LookupStep(int which, uint32_t now)
{
	Lookup &l = S.lookups[which];
	std::stable_sort(l.nodes.begin(), l.nodes.end(), [&](const DhtNode &x, const DhtNode &y) { return Nearer(x, y, l.target); });
	if (l.nodes.size() > 160)
		l.nodes.resize(160);
	int asked = 0;
	bool unasked = false;
	for (DhtNode &d : l.nodes)
	{
		if (d.state == DN_ASKED && Since(d.sentMs, now, 1500))
			d.state = DN_FAILED;
		asked += d.state == DN_ASKED;
		unasked |= d.state == DN_NEW;
	}
	// done when the 12 nearest that didn't fail have answered and 24 nodes were asked at least (crawlers answer with
	// made-up neighbours: a lookup that stops at the first answers misses the session's nodes), when nothing is left
	// to ask, or after 12 seconds
	bool done = l.asked >= 24 || Since(l.startMs, now, 8000);
	int seen = 0;
	for (const DhtNode &d : l.nodes)
	{
		if (d.state == DN_FAILED || !d.secure)
			continue;
		if (seen++ >= 12)
			break;
		if (d.state != DN_ANSWERED)
			done = false;
	}
	if (seen < 12 && !Since(l.startMs, now, 8000))
		done = false;	// not 12 honest nodes known yet
	if ((!asked && !unasked) || Since(l.startMs, now, 12000))
		done = true;
	if (done && !l.retried && !Since(l.startMs, now, 9000))
	{
		// too few answers to trust (the routers were slow, or rate-limited this device): once more from them
		int answered = 0;
		for (const DhtNode &d : l.nodes)
			answered += d.state == DN_ANSWERED && d.hasId;
		if (answered < 16 || l.asked < 24)	// (the routers, nodes that answered lately: asked again)
		{
			l.retried = true;
			done = false;
			for (DhtNode &d : l.nodes)
				if (d.state == DN_FAILED && !d.hasId)
					d.state = DN_NEW;
			for (const DhtNode &g : S.good)
			{
				bool known = false;
				for (const DhtNode &k : l.nodes)
					known |= k.a == g.a;
				if (!known)
				{
					DhtNode c = g;
					c.state = DN_NEW;
					l.nodes.push_back(c);
				}
			}
		}
	}
	if (done)
	{
		FinishLookup(which, now);
		return;
	}
	// announcing: to the 16 nearest honest nodes so far as they answer (a joiner is found sooner), the final nearest
	// get it when the lookup ends
	if (l.announce && Since(l.startMs, now, 1500))
	{
		int n = 0;
		for (DhtNode &d : l.nodes)
			if (d.secure && d.state == DN_ANSWERED && n++ < 16 && !d.announced && !d.token.empty())
			{
				SendAnnounce(which, d, now);
				d.announced = true;
			}
	}
	int secureSeen = 0, otherSeen = 0;
	for (DhtNode &d : l.nodes)
	{
		if (asked >= 8)
			break;
		if (d.state == DN_FAILED)
			continue;
		if (d.hasId && (d.secure ? ++secureSeen > 16 : ++otherSeen > 8))
			continue;
		if (d.state == DN_NEW)
		{
			SendGetPeers(which, d.a, false, now);
			d.state = DN_ASKED;
			d.sentMs = now;
			asked++;
			l.asked++;
		}
	}
}

bool IsMine(const Addr &a)
{
	if (a == S.publicV4 || a == S.router || a == S.seen)
		return true;
	for (const Cand &c : S.local)
		if (c.a == a)
			return true;
	return false;
}

// An address announced under one of the session's names, from the node at from. Some nodes make addresses up: one
// that a second node gives too is tried every 400 ms, others every second (fewer packets to strangers)
void Found(int which, const Addr &a, const Addr &from, uint32_t now)
{
	if (!a.Valid() || !a.V4() || IsMine(a))
		return;
	S.lookups[which].found++;
	bool confirmed = false, known = false;
	for (auto &x : S.sources)
		if (x.first == a)
		{
			known = true;
			confirmed |= x.second != from.V4();
		}
	if (!known)
	{
		if (S.sources.size() >= 512)
			S.sources.erase(S.sources.begin());
		S.sources.push_back({a, from.V4()});
	}
	const uint32_t every = confirmed ? 400 : 1000;
	if (S.role == R_MEMBER && which == L_HOST)
	{
		S.hostAddrs = true;
		AddProbe(a, C_DHT, now, 15000, every);
	}
	else if (S.role == R_HOST && which == L_JOIN)
	{
		// a joiner: sending to it lets its packets through this NAT (and its NAT lets these in once it sent here)
		for (const Peer &p : S.peers)
			for (const Path &x : p.paths)
				if (x.a == a && x.ackMs && !Since(x.ackMs, now, 10000))
					return;	// a player already here
		for (auto &t : S.tried)
			if (t.first == a)
			{
				if (!Since(t.second, now, 60000) || !AddProbe(a, C_DHT, now, 12000, every))
					return;
				t.second = now;
				return;
			}
		if (!AddProbe(a, C_DHT, now, 12000, every))
			return;
		if (S.tried.size() > 256)
			S.tried.erase(S.tried.begin());
		S.tried.push_back({a, now});
		P2PLOG("DHT: a joiner at %s? sending to it\n", a.Str().c_str());
	}
}

void OnDht(const Addr &from, const uint8_t *p, size_t n, uint32_t now)
{
	const uint8_t *e = p + n;
	if (BSkip(p, e) != e)
		return;
	const uint8_t *ts, *ys;
	size_t tn, yn;
	if (!BStr(BGet(p, e, "t"), e, &ts, &tn) || tn != 2 || !BStr(BGet(p, e, "y"), e, &ys, &yn) || yn != 1)
		return;
	const uint16_t tid = (uint16_t)(ts[0] << 8 | ts[1]);
	auto tx = std::find_if(S.txs.begin(), S.txs.end(), [&](const DhtTx &t) { return t.tid == tid && t.a == from; });
	if (tx == S.txs.end())
		return;	// not an answer to this device (queries to it go unanswered: it's read-only)
	const DhtTx done = *tx;
	S.txs.erase(tx);
	S.dhtAnswers++;
	Lookup *l = done.lookup >= 0 ? &S.lookups[done.lookup] : NULL;
	DhtNode *node = NULL;
	if (l && !done.poll)
		for (DhtNode &d : l->nodes)
			if (d.a == from)
				node = &d;
	const uint8_t *r = BGet(p, e, "r");
	if (ys[0] != 'r' || !r)
	{
		if (s_verbose)
		{
			const uint8_t *err = BGet(p, e, "e"), *s = NULL;
			size_t sn = 0;
			if (err && *err == 'l')
				BStr(BSkip(err + 1, e), e, &s, &sn);
			P2PVLOG("DHT: %s from %s: error %.*s\n", done.lookup < 0 ? "announce" : "query", from.Str().c_str(), (int)sn, s ? (const char *)s : "");
		}
		if (node)
			node->state = DN_FAILED;
		return;
	}
	if (!l)
	{
		P2PVLOG("DHT: announce taken by %s\n", from.Str().c_str());
		return;	// an announce's answer
	}
	const uint8_t *s;
	size_t sn;
	if (node)
	{
		node->state = DN_ANSWERED;
		if (BStr(BGet(r, e, "id"), e, &s, &sn) && sn == 20)
		{
			memcpy(node->id, s, 20);
			node->hasId = true;
			node->secure = SecureId(node->id, node->a);
		}
		if (BStr(BGet(r, e, "token"), e, &s, &sn) && sn <= 64)
			node->token.assign((const char *)s, sn);
	}
	if (node && node->hasId)
		NoteGood(*node, now);
	// "values": addresses announced under the hash, 6 bytes each. Some nodes make them up, random IPs with the asking
	// socket's own port (this socket's port is random, so a real player shares it 1 time in 16,000) or dozens at
	// once (a session has a few joiners): such a node's addresses are never tried
	const uint8_t *v = BGet(r, e, "values");
	bool poisoned = false;
	for (const Addr &x : S.poisoners)
		poisoned |= x.SameIp(from);
	if (v && *v == 'l' && !poisoned)
	{
		int count = 0;
		for (const uint8_t *w = v + 1; w && w < e && *w != 'e'; w = BSkip(w, e))
			if (BStr(w, e, &s, &sn) && sn == 6)
			{
				const Addr a = Addr::V4At(s);
				count++;
				poisoned |= a.port == S.port && !(S.publicV4.Valid() && a.SameIp(S.publicV4)) && !(S.router.Valid() && a.SameIp(S.router));
			}
		if (poisoned || count > 8)
		{
			P2PVLOG("DHT: %s makes addresses up (%d): ignored from now on\n", from.Str().c_str(), count);
			if (S.poisoners.size() < 256)
				S.poisoners.push_back(from);
		}
		else
			for (v++; v && v < e && *v != 'e'; v = BSkip(v, e))
				if (BStr(v, e, &s, &sn) && sn == 6)
				{
					P2PVLOG("DHT: %s has %s under %s\n", from.Str().c_str(), Addr::V4At(s).Str().c_str(), done.lookup == L_HOST ? "the host's name" : "joiners' name");
					Found(done.lookup, Addr::V4At(s), from, now);
				}
	}
	// "nodes": nearer nodes to ask, 26 bytes each (id, address)
	if (l->running && !done.poll && BStr(BGet(r, e, "nodes"), e, &s, &sn))
		for (size_t i = 0; i + 26 <= sn && l->nodes.size() < 300; i += 26)
		{
			DhtNode d;
			memcpy(d.id, s + i, 20);
			d.hasId = true;
			d.a = Addr::V4At(s + i + 20);
			if (!d.a.Valid() || !d.a.V4() || d.a.PrivateV4())
				continue;
			d.secure = SecureId(d.id, d.a);
			bool known = false;
			for (const DhtNode &k : l->nodes)
				known |= k.a == d.a;
			if (!known)
				l->nodes.push_back(d);
		}
}

void DhtTick(uint32_t now)
{
	for (size_t i = 0; i < S.txs.size();)
		if (Since(S.txs[i].sentMs, now, 3000))
			S.txs.erase(S.txs.begin() + (long)i);
		else
			i++;
	if (S.boot.empty() || S.noDht)
		return;
	if (S.role == R_HOST)
	{
		// the host under its name at the start, every 2 minutes the first 10 (a lookup that went wrong costs little),
		// then every 10 (nodes keep it about 30)
		if (!S.lookups[L_HOST].running && Since(S.hostLookupMs, now, Since(S.startMs, now, 600000) ? 600000 : 120000))
		{
			StartLookup(L_HOST, true, now);
			S.hostLookupMs = now;
		}
		// joiners: the nodes nearest their name found every 2 minutes, asked every 3 seconds (20 small packets)
		if (!S.lookups[L_JOIN].running && Since(S.joinLookupMs, now, 120000))
		{
			StartLookup(L_JOIN, false, now);
			S.joinLookupMs = now;
		}
		Lookup &j = S.lookups[L_JOIN];
		if (!j.running && !j.nearest.empty() && Since(j.pollMs, now, 3000))
		{
			for (const DhtNode &d : j.nearest)
				SendGetPeers(L_JOIN, d.a, true, now);
			j.pollMs = now;
		}
	}
	else if (S.role == R_MEMBER && S.join != J_FAILED)
	{
		// until the host answers (or after it stopped answering): where it is (the nodes nearest its name found every
		// 30 seconds, asked every 3: a host that has just started announces a few seconds later), and this device
		// under joiners' name
		// (a host that said goodbye in a session isn't coming back: the game passed its session on to a player)
		const Peer *hub = Hub();
		if ((!hub && S.join != J_READY) || (hub && hub->best < 0))
		{
			if (!S.lookups[L_HOST].running && Since(S.hostLookupMs, now, 30000))
			{
				StartLookup(L_HOST, false, now);
				S.hostLookupMs = now;
			}
			Lookup &h = S.lookups[L_HOST];
			if (!h.running && !h.nearest.empty() && Since(h.pollMs, now, 3000))
			{
				for (const DhtNode &d : h.nearest)
					SendGetPeers(L_HOST, d.a, true, now);
				h.pollMs = now;
			}
			if (!S.lookups[L_JOIN].running && Since(S.joinLookupMs, now, 30000) && Since(S.hostLookupMs, now, 1500))
			{
				StartLookup(L_JOIN, true, now);
				S.joinLookupMs = now;
			}
		}
	}
	for (int which = 0; which < 2; which++)
		if (S.lookups[which].running)
			LookupStep(which, now);
}

// ---- receiving ----

// viaServer (2026-10-31): it came through the community server (from is the server then)
void OnHello(bool ack, uint64_t sender, In &in, const Addr &from, const uint8_t *to6, uint32_t now, bool viaServer)
{
	const uint64_t dst = in.U64();
	const uint32_t ts = in.U32(), vip = in.U32();
	const uint16_t vport = in.U16();
	const uint8_t flags = in.U8();
	Cand seen;
	GetCand(in, &seen);
	std::vector<Cand> cands;
	for (int i = 0, n = in.U8(); i < n && in.ok; i++)
	{
		Cand c;
		if (GetCand(in, &c) && cands.size() < 12)
			cands.push_back(c);
	}
	const uint8_t nameLen = in.U8();
	const uint8_t *name = in.Take(nameLen);
	if (!in.ok || (dst && dst != S.node) || vip == S.vip || !vip)
		return;
	const bool full = nameLen > 0;	// an anonymous hello leaves the name as it was
	Peer *p = ByNode(sender);
	if (!p)
	{
		if (S.peers.size() >= 48)
			return;
		if (ByVip(vip))
		{
			P2PLOG("two players have the address %s: ignoring the second\n", VipStr(vip).c_str());
			return;
		}
		S.peers.emplace_back();
		p = &S.peers.back();
		p->node = sender;
		p->addedMs = p->probeMs = now;
	}
	p->vip = vip;
	p->vport = vport;
	p->hub = flags & 1;
	if (full)
	{
		const size_t nl = std::min<size_t>(nameLen, sizeof(p->name) - 1);
		for (size_t i = 0; i < nl; i++)
			p->name[i] = name[i] >= 32 && name[i] < 127 ? (char)name[i] : '?';
		p->name[nl] = 0;
	}
	for (const Cand &c : cands)
		if (c.kind != C_SERVER)
			AddPath(*p, c.a, c.kind);
	Path *x = AddPath(*p, from, viaServer ? C_SERVER : C_SEEN);
	if (!x)
		return;
	x->heardMs = p->heardMs = now;
	if (to6 && from.v6 && !viaServer)
	{
		memcpy(x->local6, to6, 16);
		x->hasLocal6 = true;
	}
	if (!ack)
		SendHello(from, sender, true, ts, x->hasLocal6 ? x->local6 : NULL, true, viaServer);	// it has the code: all of it
	else
	{
		const int rtt = (int)(now - ts);
		if (rtt >= 0 && rtt < 10000)
			x->rtt = x->rtt < 0 ? rtt : (x->rtt * 3 + rtt) / 4;
		if (!x->ackMs)	// the first answer on this path: now the name and addresses, at once
			SendHello(from, sender, false, now, x->hasLocal6 ? x->local6 : NULL, true, viaServer);
		x->ackMs = now;
		if (p->hub && !viaServer && seen.a.Valid() && !seen.a.v6 && seen.a != S.seen && !seen.a.PrivateV4())
		{
			S.seen = seen.a;	// what the host sees of this device: others may reach it there too
			GatherLocal(now);
		}
	}
	S.probes.erase(std::remove_if(S.probes.begin(), S.probes.end(), [&](const Probe &q) { return q.a == from; }), S.probes.end());
	ChooseBest(*p, now);
}

void OnOverlay(const Addr &from, const uint8_t *to6, const uint8_t *p, size_t n, uint32_t now, bool viaServer)
{
	if (S.role == R_NONE || n < kHead + kMac)
		return;
	In in(p + 2, p + n - kMac);
	const uint32_t netId = in.U32();
	const uint64_t sender = in.U64();
	if (netId != S.netId || sender == S.node || !Authentic(p, n))
		return;
	if (!S.blocked.empty() && std::find(S.blocked.begin(), S.blocked.end(), sender) != S.blocked.end())
		return;	// 2026-11-03: the server's operator took that player out
	Peer *hop = ByNode(sender);
	if (!viaServer && (S.noDirectAll || (hop && ((S.noDirectVip && hop->vip == S.noDirectVip) || (S.noDirectMembers && !hop->hub)))))
		return;	// test: nothing straight from that player
	switch (p[1])
	{
	case M_HELLO:
	case M_ACK:
		OnHello(p[1] == M_ACK, sender, in, from, to6, now, viaServer);
		break;
	case M_DATA:
	{
		const uint32_t src = in.U32(), dst = in.U32();
		const uint16_t sport = in.U16(), dport = in.U16();
		if (!in.ok || !hop)
			return;
		if (Path *x = PathTo(*hop, from))
			x->heardMs = now;
		hop->heardMs = now;
		if (dst == S.vip)
		{
			if (Peer *origin = ByVip(src))
			{
				origin->heardMs = now;
				if (origin != hop)
					origin->relayedMs = now;
			}
			Deliver(src, sport, dport, in.p, (size_t)(in.e - in.p));
		}
		else if (S.role == R_HOST)	// for another player: the host passes it on
		{
			Peer *to = ByVip(dst);
			if (to && to->best >= 0 && ByVip(src) == hop)
			{
				SendData(*to, src, dst, sport, dport, in.p, (size_t)(in.e - in.p));
				S.relayed++;
			}
		}
		break;
	}
	case M_INTRO:
	{
		const uint64_t node = in.U64();
		const uint32_t vip = in.U32();
		const uint16_t vport = in.U16();
		std::vector<Cand> cands;
		for (int i = 0, c = in.U8(); i < c && in.ok; i++)
		{
			Cand cand;
			if (GetCand(in, &cand) && cands.size() < 12)
				cands.push_back(cand);
		}
		const uint8_t nameLen = in.U8();
		const uint8_t *name = in.Take(nameLen);
		if (!in.ok || !hop || !hop->hub || node == S.node || vip == S.vip)
			return;
		Peer *q = ByNode(node);
		if (!q)
		{
			if (ByVip(vip) || S.peers.size() >= 48)
				return;
			S.peers.emplace_back();
			q = &S.peers.back();
			q->node = node;
			q->addedMs = now;
			hop = ByNode(sender);	// the vector may have moved
		}
		q->vip = vip;
		q->vport = vport;
		const size_t nl = std::min<size_t>(nameLen, sizeof(q->name) - 1);
		for (size_t i = 0; i < nl; i++)
			q->name[i] = name[i] >= 32 && name[i] < 127 ? (char)name[i] : '?';
		q->name[nl] = 0;
		for (const Cand &c : cands)
			if (c.kind != C_SERVER)
				AddPath(*q, c.a, c.kind);
		if (ServerUsable())
			AddPath(*q, ServerAddr(), C_SERVER);	// 2026-10-31: and through the server, which works whatever the NATs
		if (q->best < 0)
			q->probeMs = now;	// the other side starts now too
		P2PVLOG("introduced to %s (%s), %zu addresses\n", q->name, VipStr(vip).c_str(), cands.size());
		break;
	}
	case M_CONNECT:	// a player can't reach another: the host introduces them again
	{
		const uint32_t vip = in.U32();
		Peer *b = ByVip(vip);
		if (!in.ok || S.role != R_HOST || !hop || !b || b == hop || !Since(b->connectMs, now, 1500))
			return;
		b->connectMs = now;
		SendIntro(*hop, *b);
		SendIntro(*b, *hop);
		break;
	}
	case M_INFO_REQ:
		if (S.role == R_HOST && hop && hop->best >= 0)
		{
			Out o;
			Begin(o, M_INFO);
			const size_t len = std::min<size_t>(S.gameInfo.size(), 600);
			o.U16((uint16_t)len);
			o.Put(S.gameInfo.data(), len);
			const size_t nl = strnlen(S.name, sizeof(S.name) - 1);
			o.U8((uint8_t)nl);
			o.Put(S.name, nl);
			o.U8((uint8_t)std::min<size_t>(S.peers.size() + 1, 255));
			Seal(o);
			SendVia(*hop, hop->paths[(size_t)hop->best], o);
		}
		break;
	case M_INFO:
	{
		const uint16_t len = in.U16();
		const uint8_t *info = in.Take(len);
		const uint8_t nl = in.U8();
		const uint8_t *name = in.Take(nl);
		const uint8_t players = in.U8();
		if (!in.ok || !hop || !hop->hub || S.role != R_MEMBER || !len)
			return;	// none yet: the host's game is still opening its session
		S.hostName.assign((const char *)name, nl);
		S.hostPlayers = players;
		if (S.join == J_LOOKING || S.join == J_CONNECTING)
		{
			S.gameInfo.assign((const char *)info, len);
			S.join = J_READY;
			JoinNote(Now(), "got %s's session (%d player%s): the game joins it", S.hostName.c_str(), players, players == 1 ? "" : "s");
		}
		break;
	}
	case M_BYE:
		if (hop)
		{
			P2PLOG("%s left\n", hop->name);
			if (hop->hub && S.join != J_READY && S.join != J_NONE)
			{
				S.join = J_FAILED;
				S.why = "The host closed the session.";
				JoinNote(Now(), "the host closed the session");
			}
			S.peers.erase(S.peers.begin() + (hop - &S.peers[0]));
		}
		break;
	}
}

void Receive(const Addr &from, const uint8_t *to6, const uint8_t *p, size_t n, uint32_t now)
{
	if (n >= 20 && p[0] == 0x01 && p[1] == 0x01 && p[4] == 0x21 && p[5] == 0x12 && p[6] == 0xA4 && p[7] == 0x42)
		OnStun(p, n, now);
	else if (n > 0 && p[0] == 'd')
		OnDht(from, p, n, now);
	else if (n >= kHead + kMac && p[0] == kMagic && (!S.testFilter || SentLately(from, now)))
		OnOverlay(from, to6, p, n, now, false);
	else if (n >= 3 && p[0] == kServerMagic && ServerAddr().Valid() && from == ServerAddr())
		OnServer(p, n, now);
}

// ---- every 40 ms ----

void PeerTick(Peer &p, uint32_t now)
{
	if (ServerUsable())
		AddPath(p, ServerAddr(), C_SERVER);	// 2026-10-31: every player through the server too, kept ready
	ChooseBest(p, now);
	const bool fast = p.best < 0 && !Since(p.probeMs, now, 15000);
	// 2026-10-31: the path in use missed an answer: every path that answered lately is asked every 300 ms, so another
	// takes over within ChooseBest's 3.5 s if this one is gone
	const Path *cur = p.best >= 0 ? &p.paths[(size_t)p.best] : NULL;
	const bool suspect = cur && Since(cur->ackMs, now, 2600 + 2 * (uint32_t)std::max(cur->rtt, 0));
	static const bool debugPaths = getenv("MACPORT_P2P_DEBUG_PATHS") != NULL;	// Mac tests: each player's paths every second
	if (debugPaths && Since(p.debugMs, now, 1000))
	{
		p.debugMs = now;
		std::string line;
		for (size_t i = 0; i < p.paths.size(); i++)
		{
			const Path &x = p.paths[i];
			char b[160];
			snprintf(b, sizeof(b), " [%s%s %s ack %d ms ago, rtt %d, sent %d ms ago]", (int)i == p.best ? "*" : "", KindName(x.kind), x.a.Str().c_str(),
			         x.ackMs ? (int)(now - x.ackMs) : -1, x.rtt, x.sentMs ? (int)(now - x.sentMs) : -1);
			line += b;
		}
		P2PLOG("paths to %s%s:%s\n", p.name, suspect ? " (suspect)" : "", line.c_str());
	}
	for (size_t i = 0; i < p.paths.size(); i++)
	{
		Path &x = p.paths[i];
		uint32_t every;
		if ((int)i == p.best)
			every = suspect ? 300 : 2000;	// keeps both NATs' mappings and measures the round trip
		else if (x.ackMs && !Since(x.ackMs, now, 20000))
			every = suspect ? 300 : 5000;	// works too: kept ready
		else if (p.best < 0)
			every = fast ? 300 : Since(p.addedMs, now, 60000) ? 5000 : 2000;	// through the host for good, likely
		else
			every = Since(p.addedMs, now, 60000) ? 15000 : 3000;	// a better way may open later (the same network)
		if (Since(x.sentMs, now, every))
		{
			SendHello(x.a, p.node, false, now, x.hasLocal6 ? x.local6 : NULL, x.ackMs != 0, x.kind == C_SERVER);
			x.sentMs = now;
		}
	}
	// the host: a player that answered and said its name meets the others
	if (S.role == R_HOST && p.best >= 0 && !p.introduced && p.name[0])
	{
		p.introduced = true;
		Introduce(p);
	}
	// a member with no way to a player: the host introduces them again (both then try each other's addresses)
	if (S.role == R_MEMBER && !p.hub && p.best < 0 && Since(p.connectMs, now, Since(p.addedMs, now, 60000) ? 15000 : 5000))
	{
		if (Peer *hub = Hub())
			SendSimple(*hub, M_CONNECT, p.vip, true);
		p.connectMs = now;
	}
}

void Fail(const std::string &why)
{
	S.join = J_FAILED;
	S.why = why;
	JoinNote(Now(), "couldn't join: %s", why.c_str());
}

void JoinTick(uint32_t now)
{
	if (S.browsing && (S.role != R_MEMBER || (S.join != J_LOOKING && S.join != J_CONNECTING)))
	{
		S.browsing = false;	// found, failed or left: no more Bonjour
		dispatch_async_f(RouterQueue(), NULL, BonjourBrowse);
	}
	if (S.role != R_MEMBER || (S.join != J_LOOKING && S.join != J_CONNECTING))
		return;
	Peer *hub = Hub();
	if (hub && hub->best >= 0)
	{
		if (S.join == J_LOOKING)
		{
			S.join = J_CONNECTING;
			const Path &best = hub->paths[(size_t)hub->best];
			JoinNote(now, "reached the host, %s: %s %s, %d ms; asking for its session", hub->name, KindName(best.kind), best.a.Str().c_str(), best.rtt);
		}
		if (Since(S.infoMs, now, 1000))
		{
			SendSimple(*hub, M_INFO_REQ);
			S.infoMs = now;
		}
	}
	if (S.browsing != (S.join == J_LOOKING || S.join == J_CONNECTING))
	{
		S.browsing = !S.browsing;
		dispatch_async_f(RouterQueue(), (void *)(uintptr_t)S.browsing, BonjourBrowse);
	}
	if (S.join == J_CONNECTING && Since(S.joinMs, now, 120000))
		Fail("The host answered but its game didn't open its session. Try again in a moment.");
	else if (S.join == J_LOOKING && Since(S.joinMs, now, 75000))
	{
		const std::string code = p2p_pretty_code(S.code);
		if (!S.dhtAnswers && !S.publicV4.Valid())
			Fail("No internet connection: the session " + code + " couldn't be looked up.");
		else if (!S.hostAddrs)
			Fail("No session " + code + " found: the host isn't playing yet, or the code is wrong.");
		else
			Fail("Found the session " + code + " but its host didn't answer: its network and this one let no direct "
			     "connection through (a strict NAT on both sides). Try the other network (Wi-Fi or mobile data), turn on "
			     "UPnP or NAT-PMP on the host's router, or a VPN such as Tailscale or ZeroTier on both devices.");
	}
}

// 2026-10-31: this device's networks as a string to compare (IPv4 addresses, and which interfaces have global IPv6: its
// temporary addresses change by themselves). A change (Wi-Fi <-> mobile data, another Wi-Fi) asks STUN, the server, the
// DHT and every player again at once, instead of waiting for the paths to go quiet.
std::string NetworkSignature()
{
	std::vector<std::string> parts;
	ifaddrs *list = NULL;
	if (getifaddrs(&list) == 0)
	{
		for (ifaddrs *i = list; i; i = i->ifa_next)
		{
			if (!i->ifa_addr || !(i->ifa_flags & IFF_UP) || (i->ifa_flags & IFF_LOOPBACK))
				continue;
			Addr a = Addr::From(i->ifa_addr);
			a.port = 1;
			if (i->ifa_addr->sa_family == AF_INET && (a.V4() >> 16) != 0xA9FE)
				parts.push_back(std::string(i->ifa_name) + "=" + a.Str());
			else if (i->ifa_addr->sa_family == AF_INET6 && a.GlobalV6())
				parts.push_back(std::string(i->ifa_name) + "=v6");
		}
		freeifaddrs(list);
	}
	std::sort(parts.begin(), parts.end());
	parts.erase(std::unique(parts.begin(), parts.end()), parts.end());
	std::string sig;
	for (const std::string &s : parts)
		sig += s + " ";
	return sig;
}

void NetworkChanged(uint32_t now, const char *why)
{
	P2PLOG("network: %s: asking again how players reach this device\n", why);
	S.publicV4 = S.seen = S.srv.seen = Addr();
	S.symmetric = S.v6Works = false;
	for (Stun &st : S.stun)
	{
		st.gotMs = st.roundMs = st.sentMs = 0;
		st.tries = 0;
		st.mapped = Addr();
	}
	GatherLocal(now);
	S.srv.helloMs = 0;	// the server sees a new address: a new cookie, and it moves this device's place
	S.srv.hasCookie = false;
	for (Peer &p : S.peers)
	{
		p.probeMs = now;
		for (Path &x : p.paths)
			x.sentMs = 0;
	}
	if (S.role == R_HOST)
		S.hostLookupMs = 0;	// the host's new address under its session's name
	else if (S.role == R_MEMBER)
		S.joinLookupMs = 0;
}

void CheckNetwork(uint32_t now)
{
	if (S.netCheckMs && !Since(S.netCheckMs, now, 2000))
		return;
	const bool first = !S.netCheckMs;
	S.netCheckMs = now;
	std::string sig = NetworkSignature();
	if (sig == S.netSig)
		return;
	if (!first)
		NetworkChanged(now, sig.empty() ? "no network" : ("now " + sig).c_str());
	S.netSig.swap(sig);
}

bool OpenSocket(uint16_t prefer = 0);	// below

// 2026-10-31: iOS takes the sockets of a suspended app away now and then; its operations then fail. A new one (on the
// same port if it's free), then everything asked again as after a network change.
void ReopenSocket(uint32_t now)
{
	if (S.reopenMs && !Since(S.reopenMs, now, 1000))
		return;
	S.reopenMs = now;
	S.sockBroken = false;
	const uint16_t port = S.port;
	if (S.sock >= 0)
		close(S.sock);
	S.sock = -1;
	if (!OpenSocket(port))
	{
		P2PLOG("the UDP socket was taken away and couldn't be opened again\n");
		return;
	}
	P2PLOG("the UDP socket was taken away (the app in the background?): a new one, port %u\n", S.port);
	if (S.port != port)
		dispatch_async_f(RouterQueue(), (void *)(uintptr_t)S.port, RouterStart);
	NetworkChanged(now, "a new socket");
}

void Tick(uint32_t now)
{
	ServerTick(now);	// 2026-10-31: outside a session too, for the launcher's list
	if (S.role == R_NONE)
	{
		JoinTick(now);	// stops a Bonjour browse
		return;
	}
	CheckNetwork(now);
	// Mac test (2026-10-31): every direct path dies this many seconds into the session (a NAT that forgets, Wi-Fi gone)
	static const int cut = getenv("MACPORT_P2P_TEST_CUT") ? atoi(getenv("MACPORT_P2P_TEST_CUT")) : 0;
	if (cut && !S.noDirectAll && Since(S.startMs, now, (uint32_t)cut * 1000))
	{
		S.noDirectAll = true;
		P2PLOG("test: direct paths cut\n");
	}
	if (Since(S.localMs, now, 30000))
		GatherLocal(now);
	StunTick(now);
	DhtTick(now);
	for (size_t i = 0; i < S.probes.size();)
	{
		Probe &q = S.probes[i];
		if (Reached(q.untilMs, now))
		{
			S.probes.erase(S.probes.begin() + (long)i);
			continue;
		}
		if (Since(q.sentMs, now, q.every))
		{
			SendHello(q.a, 0, false, now, NULL, false);
			q.sentMs = now;
		}
		i++;
	}
	for (Peer &p : S.peers)
		PeerTick(p, now);
	// players gone quiet (the game has dropped them by then); a member keeps the host, which may come back
	for (size_t i = 0; i < S.peers.size();)
	{
		const Peer &p = S.peers[i];
		if (!p.hub && Since(p.heardMs ? p.heardMs : p.addedMs, now, S.role == R_HOST ? 45000 : 90000))
		{
			P2PLOG("%s (%s): gone quiet, forgotten\n", p.name, VipStr(p.vip).c_str());
			S.peers.erase(S.peers.begin() + (long)i);
		}
		else
			i++;
	}
	JoinTick(now);
}

void *Loop(void *)
{
	pthread_setname_np("macport.p2p");
	static uint8_t buf[2048];
	for (;;)
	{
		pollfd pf = { S.sock, POLLIN, 0 };
		poll(&pf, 1, 40);
		bool broken = (pf.revents & POLLNVAL) != 0;
		for (int i = 0; i < 256; i++)
		{
			sockaddr_storage from;
			iovec iov = { buf, sizeof(buf) };
			alignas(cmsghdr) char ctl[128];
			msghdr m = {};
			m.msg_name = &from;
			m.msg_namelen = sizeof(from);
			m.msg_iov = &iov;
			m.msg_iovlen = 1;
			m.msg_control = ctl;
			m.msg_controllen = sizeof(ctl);
			const ssize_t n = recvmsg(S.sock, &m, MSG_DONTWAIT);
			if (n <= 0)
			{
				broken |= n < 0 && (errno == EBADF || errno == ENOTCONN || errno == ENOTSOCK || errno == EPIPE);
				break;
			}
			uint8_t to6[16];
			bool hasTo6 = false;
			for (cmsghdr *c = CMSG_FIRSTHDR(&m); c; c = CMSG_NXTHDR(&m, c))
				if (c->cmsg_level == IPPROTO_IPV6 && c->cmsg_type == IPV6_PKTINFO)
				{
					const in6_pktinfo *pi = (const in6_pktinfo *)CMSG_DATA(c);
					if (!IN6_IS_ADDR_V4MAPPED(&pi->ipi6_addr))
					{
						memcpy(to6, pi->ipi6_addr.s6_addr, 16);
						hasTo6 = true;
					}
				}
			const Addr a = Addr::From((const sockaddr *)&from);
			Lock();
			Receive(a, hasTo6 ? to6 : NULL, buf, (size_t)n, Now());
			Unlock();
		}
		Lock();
		if (broken || S.sockBroken)
			ReopenSocket(Now());
		Tick(Now());
		Unlock();
	}
	return NULL;
}

// The internet socket, on a random port (MACPORT_P2P_PORT for tests): DHT nodes that make addresses up give them the
// asking socket's port, which then tells them apart from players'; a fresh port also has no stale NAT mapping.
// prefer: the port of a socket iOS took away (2026-10-31)
bool OpenSocket(uint16_t prefer)
{
	int s = socket(AF_INET6, SOCK_DGRAM, IPPROTO_UDP);
	S.family = AF_INET6;
	if (s >= 0)
	{
		int off = 0, on = 1;
		setsockopt(s, IPPROTO_IPV6, IPV6_V6ONLY, &off, sizeof(off));
		setsockopt(s, IPPROTO_IPV6, IPV6_RECVPKTINFO, &on, sizeof(on));
	}
	else
	{
		s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
		S.family = AF_INET;
	}
	if (s < 0)
	{
		P2PLOG("no UDP socket (%d)\n", errno);
		return false;
	}
	const int on = 1, big = 1 << 20;
	setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));
	setsockopt(s, SOL_SOCKET, SO_RCVBUF, &big, sizeof(big));
	setsockopt(s, SOL_SOCKET, SO_SNDBUF, &big, sizeof(big));
	fcntl(s, F_SETFL, fcntl(s, F_GETFL) | O_NONBLOCK);
	const char *want = getenv("MACPORT_P2P_PORT");
	const uint16_t ports[2] = { (uint16_t)(prefer ? prefer : want ? atoi(want) : 20000 + arc4random_uniform(40000)), 0 };
	for (uint16_t port : ports)
	{
		Addr any;
		any.v6 = S.family == AF_INET6;
		any.port = port ? port : 1;
		sockaddr_storage ss;
		socklen_t len = ToSock(any, &ss);
		((sockaddr_in6 *)&ss)->sin6_port = htons(port);	// sin_port sits at the same offset
		if (bind(s, (const sockaddr *)&ss, len) == 0)
			break;
	}
	sockaddr_storage ss;
	socklen_t len = sizeof(ss);
	getsockname(s, (sockaddr *)&ss, &len);
	S.port = Addr::From((const sockaddr *)&ss).port;
	S.sock = s;
	return S.port != 0;
}

void EnsureThread()
{
	if (S.threadUp)
		return;
	S.threadUp = true;
	if (!OpenSocket())
		return;
	pthread_t t;
	pthread_create(&t, NULL, Loop, NULL);
	pthread_detach(t);
}

// The STUN servers' and DHT routers' addresses, once (a lookup may take seconds: off the lock)
void Resolve()
{
	static const char *const kStun[] = { "stun.l.google.com:19302", "stun1.l.google.com:19302", "stun.cloudflare.com:3478" };
	static const char *const kBoot[] = { "router.bittorrent.com:6881", "dht.transmissionbt.com:6881", "router.utorrent.com:6881",
	                                     "dht.libtorrent.org:25401", "dht.aelitis.com:6881" };
	auto resolve = [](const char *hostPort, int family, std::vector<Addr> &out, size_t max) {
		const char *colon = strchr(hostPort, ':');
		const std::string host(hostPort, (size_t)(colon - hostPort));
		addrinfo hints = {};
		hints.ai_family = family;
		hints.ai_socktype = SOCK_DGRAM;
		addrinfo *res = NULL;
		if (getaddrinfo(host.c_str(), colon + 1, &hints, &res) != 0)
			return;
		size_t n = 0;
		for (addrinfo *a = res; a && n < max; a = a->ai_next)
		{
			const Addr x = Addr::From(a->ai_addr);
			if (x.Valid())
				out.push_back(x), n++;
		}
		freeaddrinfo(res);
	};
	std::vector<Addr> stun, boot;
	for (const char *h : kStun)
	{
		resolve(h, AF_INET, stun, 1);
		resolve(h, AF_INET6, stun, 1);
	}
	for (const char *h : kBoot)
		resolve(h, AF_INET, boot, 2);
	Lock();
	S.stun.clear();
	for (const Addr &a : stun)
		if (!a.v6 || S.family == AF_INET6)
		{
			Stun st;
			st.server = a;
			S.stun.push_back(st);
		}
	S.boot = boot;
	S.resolved = true;
	S.resolving = false;
	Unlock();
	P2PLOG("internet: %zu STUN server addresses, %zu DHT routers\n", stun.size(), boot.size());
}

void StartSession(const std::string &code, int role, uint32_t now)
{
	EnsureNode();
	EnsureThread();
	TakePending(now);	// the player's server, set just before
	S.role = role;
	S.code = code;
	if (code != S.lastRoom)
		S.lastRoom.clear();	// 2026-11-01: another session than the server's: the game doesn't go back to that one
	// from the code: the key every packet's MAC uses, the network id, the DHT's two names for the session
	const std::string k = "gtavmp-p2p-1|" + code;
	CC_SHA256(k.data(), (CC_LONG)k.size(), S.key);
	uint8_t h[CC_SHA256_DIGEST_LENGTH];
	std::string n = "net|";
	n.append((const char *)S.key, sizeof(S.key));
	CC_SHA256(n.data(), (CC_LONG)n.size(), h);
	S.netId = (uint32_t)h[0] << 24 | (uint32_t)h[1] << 16 | (uint32_t)h[2] << 8 | h[3];
	for (int which = 0; which < 2; which++)
	{
		std::string s = which == L_HOST ? "host|" : "join|";
		s.append((const char *)S.key, sizeof(S.key));
		CC_SHA1(s.data(), (CC_LONG)s.size(), S.hash[which]);
		S.lookups[which] = Lookup();
	}
	S.peers.clear();
	S.probes.clear();
	S.tried.clear();
	S.sources.clear();
	S.txs.clear();
	S.gameInfo.clear();
	S.hostName.clear();
	S.why.clear();
	S.join = J_NONE;
	S.hostAddrs = false;
	S.inGameSession = false;
	S.hostLookupMs = S.joinLookupMs = S.infoMs = S.connectMs = 0;
	S.startMs = now;
	S.dhtAnswers = 0;
	S.seen = Addr();
	// 2026-10-31: the server registers this session at once (a joiner's invite may name another, compat_P2pJoin)
	S.srv.session = Addr();
	S.srv.found = S.srv.missNoted = S.srv.inSession = false;
	S.srv.helloMs = S.srv.lookupMs = 0;
	if (S.srv.state == SS_UNREACHABLE)
		S.srv.tries = 0;
	char name[32] = "";
	if (compat_OnlineProfile(NULL, name, sizeof(name)))
		strlcpy(S.name, name, sizeof(S.name));
	GatherLocal(now);
	if (!S.resolved && !S.resolving)
	{
		S.resolving = true;
		std::thread(Resolve).detach();
	}
	if (!S.routerAsked && S.port)
	{
		S.routerAsked = true;
		dispatch_async_f(RouterQueue(), (void *)(uintptr_t)S.port, RouterStart);
	}
}

void Leave(uint32_t now)
{
	if (S.role == R_NONE)
		return;
	for (Peer &p : S.peers)
		SendSimple(p, M_BYE);
	P2PLOG("left the session %s (%u packets passed on for others)\n", p2p_pretty_code(S.code).c_str(), S.relayed);
	// 2026-10-31: the server forgets the session now (joiners would find a host that's gone for 45 s otherwise)
	ServerBye();
	const bool other = S.srv.session.Valid() && S.srv.session != S.srv.a;
	S.srv.session = Addr();
	S.srv.inSession = S.srv.found = false;
	if (S.srv.state == SS_REGISTERED || other)
	{
		S.srv.state = S.srv.a.Valid() ? SS_ASKING : S.srv.spec.empty() ? SS_NONE : SS_RESOLVING;
		S.srv.tries = 0;
		S.srv.helloMs = 0;
	}
	S.role = R_NONE;
	S.peers.clear();
	S.blocked.clear();
	S.probes.clear();
	S.join = J_NONE;
	S.relayed = 0;
	for (Lookup &l : S.lookups)
		l.running = false;
	(void)now;
}

std::string StatusLocked(uint32_t now)
{
	const std::string code = p2p_pretty_code(S.code);
	if (S.join == J_FAILED)
		return S.why;
	if (S.join == J_LOOKING)
		return S.hostAddrs ? "Found session " + code + " on the internet: waiting for its host to answer…" :
		       ServerAddr().Valid() ? "Looking for session " + code + " on the server and the internet (BitTorrent's DHT)…" :
		       "Looking for session " + code + " on the internet (BitTorrent's DHT)…";
	if (S.join == J_CONNECTING)
		return "Connected to " + std::string(Hub() ? Hub()->name : "the host") + ": getting its session…";
	if (S.role == R_NONE)
		return "";
	std::string s;
	if (S.router.Valid())
		s = "Your router opened a port: players anywhere reach this device directly.";
	else if (S.publicV4.Valid() && !S.symmetric)
		s = "Players elsewhere reach this device directly (both sides send at once through the NATs).";
	else if (S.symmetric)
		s = "This network's NAT is strict: players behind strict NATs too reach this device through the host.";
	else if (!S.dhtAnswers && Since(S.startMs, now, 15000))
		s = "No answer from the internet yet: only players on this network can join for now.";
	else
		s = "Checking how players elsewhere can reach this device…";
	if (S.v6Works)
		s += " IPv6 works here.";
	// 2026-10-31: the community server
	const std::string server = S.srv.name.empty() ? ServerAddr().Str() : "\"" + S.srv.name + "\"";
	if (ServerUsable())
		s += " Through the server " + server + " (" + std::to_string(std::max(S.srv.rtt, 0)) + " ms) for players who can't connect directly.";
	else if (ServerAddr().Valid() && S.srv.state == SS_BANNED)	// 2026-11-03
		s += " " + RemovalText(S.srv.banKind, (unsigned)std::max(S.srv.banMinutes, 0), S.srv.banWhy) + ".";
	else if (ServerAddr().Valid() && S.srv.state == SS_PASSWORD)	// 2026-11-12
		s += " The server " + server + (S.srv.password.empty() ? " has a join password (launcher › Settings › GTA Online): players find the session through the DHT."
		                                                       : " didn't take this device's join password: players find the session through the DHT.");
	else if (ServerAddr().Valid() && (S.srv.state == SS_UNREACHABLE || S.srv.state == SS_REFUSED))
		s += S.srv.state == SS_REFUSED ? " The server " + server + " turned this device away (full)." :
		     " The server " + ServerAddr().Str() + " doesn't answer: players find the session through the DHT.";
	return s;
}

} // namespace

// ---- for online.mm, the launcher and the trainer ----

std::string p2p_read_target(const char *text)
{
	std::string code;
	std::vector<Cand> addrs;
	if (!ParseTarget(text, &code, &addrs))
		return "";
	if (addrs.empty())
		return code;
	Out o;
	o.U8((uint8_t)addrs.size());
	for (const Cand &c : addrs)
		PutCand(o, c.a, c.kind);
	return "gtavmp:2." + code + "." + B64(o.b, o.n);
}

std::string p2p_target_code(const std::string &target)
{
	std::string code;
	return ParseTarget(target.c_str(), &code, NULL) ? p2p_pretty_code(code) : "";
}

std::string p2p_new_code()
{
	std::string code;
	for (int i = 0; i < 12; i++)
		code += kCodeDigits[arc4random_uniform(32)];
	return code;
}

std::string p2p_pretty_code(const std::string &code)
{
	if (code.size() != 12)
		return code;
	return code.substr(0, 4) + "-" + code.substr(4, 4) + "-" + code.substr(8, 4);
}

void p2p_game_session(const std::string &state, bool host, const std::string &gameInfo, const std::string &code)
{
	if (s_active.load() != 1)
		return;
	Lock();
	const uint32_t now = Now();
	if (state == "session")
	{
		// the host opens its session to the internet under its code (a member that became the game's host when the
		// host left keeps the session it's in: its players use that code). 2026-11-01: a game the server named its own
		// session's host hosts under that session's code, and keeps it (online.mm passes the player's own code each time)
		const bool inRoom = S.role == R_HOST && !S.srv.room.empty() && S.code == S.srv.room;
		const std::string hostCode = host && !S.roomHost.empty() ? S.roomHost : inRoom ? S.code : code;
		if (host && !gameInfo.empty() && hostCode.size() == 12 && (S.role == R_NONE || (S.role == R_MEMBER && !S.inGameSession) ||
		                                                           (S.role == R_HOST && S.code != hostCode)))
		{
			StartSession(hostCode, R_HOST, now);
			P2PLOG("hosting: code %s, UDP %u%s\n", p2p_pretty_code(hostCode).c_str(), S.port, hostCode == S.srv.room ? " (the server's session)" : "");
		}
		else if (host && S.role == R_MEMBER && S.inGameSession && !S.srv.room.empty() && S.code == S.srv.room)
		{
			// 2026-11-01: the server's session's host left and the game handed the session to this device: it hosts
			// it now (the server and the DHT send newcomers here; its players stay as they are)
			S.role = R_HOST;
			S.join = J_NONE;
			for (Peer &p : S.peers)
				p.hub = false;
			S.srv.found = S.srv.missNoted = false;
			S.srv.helloMs = S.hostLookupMs = 0;
			P2PLOG("the game made this device the host of the server's session %s: hosting it\n", p2p_pretty_code(S.code).c_str());
		}
		S.roomHost.clear();
		if (!S.srv.room.empty() && S.code == S.srv.room)
			S.lastRoom = S.code;
		if (S.role == R_HOST)
			S.gameInfo = gameInfo;
		S.inGameSession = true;
	}
	else if (state == "alone" && (S.lastState == "session" || S.lastState == "connecting") && S.join != J_LOOKING && S.join != J_CONNECTING)
		Leave(now);	// the game left its session (the player, a kick, the host gone) or couldn't join it
	S.lastState = state;
	Unlock();
}

// batch 153 (2026-11-13): the weapons the community server's operator allows in its own session, -1 the hosts decide
long long p2p_server_weapons()
{
	Lock();
	const long long weapons = S.srv.weapons;
	Unlock();
	return weapons;
}

std::string p2p_server_room()
{
	Lock();
	const std::string room = S.srv.room;
	Unlock();
	return room;
}

std::string p2p_current_session(bool *serversOwn)
{
	Lock();
	const std::string code = S.role != R_NONE ? S.code : std::string();
	// batch 157: or the one it was last in while the server named it (its welcome can be late after the server's address
	// changes; StartSession clears lastRoom for any other code)
	if (serversOwn)
		*serversOwn = !code.empty() && ((!S.srv.room.empty() && code == S.srv.room) || code == S.lastRoom);
	Unlock();
	return code;
}

std::string p2p_invite()
{
	Lock();
	std::string invite;
	if (S.role == R_HOST)
	{
		// the code and up to 6 of the host's addresses (the internet's first): the invite reaches it with no DHT. 2026-10-31:
		// the host's server first (a friend joins through it without setting it; batch 103's builds try it as an address)
		Out o;
		const bool server = ServerUsable();
		const size_t n = std::min<size_t>(S.local.size(), server ? 5 : 6);
		o.U8((uint8_t)(n + server));
		if (server)
			PutCand(o, ServerAddr(), C_SERVER);
		for (size_t i = 0; i < n; i++)
			PutCand(o, S.local[i].a, S.local[i].kind);
		invite = "gtavmp:2." + S.code + "." + B64(o.b, o.n);
	}
	Unlock();
	return invite;
}

P2pView p2p_view()
{
	P2pView v;
	Lock();
	const uint32_t now = Now();
	v.role = S.role == R_HOST ? 1 : S.role == R_MEMBER ? 2 : 0;
	v.join = S.join == J_FAILED ? -1 : S.join == J_LOOKING ? 1 : S.join == J_CONNECTING ? 2 : S.join == J_READY ? 3 : 0;
	v.code = S.code.empty() ? "" : p2p_pretty_code(S.code);
	if (Peer *hub = Hub())
		v.host = hub->name;
	v.status = StatusLocked(now);
	if (ServerUsable())
		v.server = S.srv.name.empty() ? ServerAddr().Str() : S.srv.name;
	for (const Peer &p : S.peers)
	{
		const bool relayed = p.best < 0 && p.relayedMs && !Since(p.relayedMs, now, 10000);
		const int route = p.best < 0 ? (relayed ? 2 : 0) : p.paths[(size_t)p.best].kind == C_SERVER ? 3 : 1;
		v.players.push_back({p.name, route, p.best >= 0 ? p.paths[(size_t)p.best].rtt : -1});
	}
	Unlock();
	return v;
}

// ---- the community server, for online.mm, the launcher and the trainer (2026-10-31) ----

void p2p_set_server(const std::string &spec)
{
	os_unfair_lock_lock(&s_pending.lock);
	if (s_pending.spec != spec)
	{
		s_pending.spec = spec;
		s_pending.changed = true;
	}
	os_unfair_lock_unlock(&s_pending.lock);
}

void p2p_set_server_password(const std::string &password)
{
	os_unfair_lock_lock(&s_pending.lock);
	if (s_pending.password != password)
	{
		s_pending.password = password;
		s_pending.changed = true;
	}
	os_unfair_lock_unlock(&s_pending.lock);
}

void p2p_set_listing(bool listed, int players, const std::string &mods, const std::string &build, const std::string &note,
                     const std::string &forCode)
{
	os_unfair_lock_lock(&s_pending.lock);
	if (s_pending.listed != listed || s_pending.players != players || s_pending.mods != mods || s_pending.build != build || s_pending.note != note ||
	    s_pending.listCode != forCode)
	{
		s_pending.listCode = forCode;
		s_pending.listed = listed;
		s_pending.players = players;
		s_pending.mods = mods;
		s_pending.build = build;
		s_pending.note = note;
		s_pending.changed = true;
	}
	os_unfair_lock_unlock(&s_pending.lock);
}

// Asking about the server (the launcher's GTA Online page and settings, the trainer) keeps this device in touch with it
// for 6 s: registered, its round trip and its list current
P2pServerView p2p_server_view()
{
	P2pServerView v;
	os_unfair_lock_lock(&s_pending.lock);
	const std::string spec = s_pending.spec;
	os_unfair_lock_unlock(&s_pending.lock);
	v.spec = spec;
	if (spec.empty())
		return v;
	Lock();
	EnsureNode();
	EnsureThread();
	const uint32_t now = Now();
	S.srv.listWantMs = now;
	std::string host, port;
	SplitSpec(spec, &host, &port);
	if (S.srv.spec != spec || S.srv.state == SS_RESOLVING || (S.srv.state == SS_NONE && !S.srv.a.Valid()))
	{
		v.state = 1;
		v.status = "Looking up " + host + "…";
	}
	else
	{
		v.name = S.srv.name;
		v.rttMs = S.srv.rtt;
		v.sessions = S.srv.sessions;
		v.players = S.srv.players;
		switch (S.srv.state)
		{
		case SS_REGISTERED:
			v.state = 2;
			v.status = "Connected · " + std::to_string(std::max(S.srv.rtt, 0)) + " ms · " + std::to_string(S.srv.sessions) + " public session" +
			           (S.srv.sessions == 1 ? "" : "s") + " · " + std::to_string(S.srv.players) + " player" + (S.srv.players == 1 ? "" : "s");
			v.playerId = PlayerIdText();	// 2026-11-03: what its operator sees
			break;
		case SS_NO_ADDRESS:
			v.state = -1;
			v.status = "No such address: " + host + ". Check what the server's owner gave you.";
			break;
		case SS_UNREACHABLE:
			v.state = -1;
			v.status = "No answer from " + S.srv.a.Str() + ": the server isn't running, or its UDP port " + port + " isn't forwarded to it.";
			break;
		case SS_REFUSED:
			v.state = -1;
			v.status = "The server turned this device away: it's full, or too many players connect from this address.";
			break;
		case SS_BANNED:	// 2026-11-03
			v.state = -1;
			v.status = RemovalText(S.srv.banKind, (unsigned)std::max(S.srv.banMinutes, 0), S.srv.banWhy) + ".";
			v.playerId = PlayerIdText();
			break;
		case SS_PASSWORD:	// 2026-11-12
			v.state = -1;
			v.needsPassword = true;
			v.status = S.srv.password.empty() ? "This server has a join password: type the one its owner gave you in Server Password."
			                                  : "The server didn't take this password: its owner may have changed it.";
			break;
		default:
			v.state = 1;
			v.status = "Asking " + S.srv.a.Str() + "…";
		}
	}
	Unlock();
	return v;
}

// 2026-11-09 (a server host: a longer Chinese room name showed as "å¬çæ¡¡..."): only valid UTF-8. A character cut at the end
// is left out, a bad byte anywhere else becomes "?". (The checks are the ones NSString's own decoder makes, so it never refuses this.)
std::string p2p_whole_utf8(const std::string &s)
{
	std::string out;
	out.reserve(s.size());
	for (size_t i = 0; i < s.size();)
	{
		const uint8_t c = (uint8_t)s[i];
		const size_t n = c < 0x80 ? 1 : c >= 0xC2 && c <= 0xDF ? 2 : c >= 0xE0 && c <= 0xEF ? 3 : c >= 0xF0 && c <= 0xF4 ? 4 : 0;
		if (!n)
		{
			out += '?';
			i++;
			continue;
		}
		const uint8_t lo = c == 0xE0 ? 0xA0 : c == 0xF0 ? 0x90 : 0x80, hi = c == 0xED ? 0x9F : c == 0xF4 ? 0x8F : 0xBF;
		size_t got = 1;
		while (got < n && i + got < s.size())
		{
			const uint8_t b = (uint8_t)s[i + got];
			if (b < (got == 1 ? lo : 0x80) || b > (got == 1 ? hi : 0xBF))
				break;
			got++;
		}
		if (got == n)
		{
			out.append(s, i, n);
			i += n;
		}
		else if (i + got == s.size())
			break;	// the text ends inside this character
		else
		{
			out += '?';
			i++;
		}
	}
	return out;
}
std::vector<P2pListed> p2p_server_sessions()
{
	p2p_server_view();	// keeps asking
	Lock();
	std::vector<P2pListed> list = S.srv.state == SS_REGISTERED ? S.srv.list : std::vector<P2pListed>();
	Unlock();
	return list;
}

// 2026-11-07 (game batch 143; a Chinese server's operator: "we cannot identify the offender's ID to kick or ban them"):
// this player's id on its community server, which the game sends the session's others with its name's colour (every
// 3 s) for their trainers' player lists, so a player reporting a griefer can give the id the operator lists, kicks and
// bans by. 0 and "" while not registered there (the id is made from the server's code, known once it answered).
COMPAT_EXPORT int compat_OnlineServerPlayerId(char *out, unsigned len)
{
	if (!out || len < 13)
		return 0;
#if defined(__APPLE__) && !TARGET_OS_IPHONE
	const char *test = getenv("MACPORT_TEST_SERVER_ID");	// game batch 171, Mac tests: an id as a server would give (12 hex digits)
	if (test && *test)
	{
		strlcpy(out, test, len);
		return 1;
	}
#endif
	Lock();
	const std::string id = S.srv.state == SS_REGISTERED && ServerAddr().Valid() ? PlayerIdText() : std::string();
	Unlock();
	strlcpy(out, id.c_str(), len);
	return id.empty() ? 0 : 1;
}

std::string p2p_server_target(const std::string &code)
{
	Lock();
	const Addr a = S.srv.a;
	Unlock();
	if (!a.Valid())
		return code;
	Out o;
	o.U8(1);
	PutCand(o, a, C_SERVER);
	return "gtavmp:2." + code + "." + B64(o.b, o.n);
}

// ---- for the game (batch 103: netsocket_pc.cpp, nethardware_pc.cpp, macport_online.cpp) ----

// Whether the game's socket comes here: the sandbox (alone, hosting, joining), decided once. MACPORT_P2P=0 (Mac
// tests) keeps batch 99's plain LAN sockets.
COMPAT_EXPORT int compat_P2pActive(void)
{
	int a = s_active.load();
	if (a < 0)
	{
		const char *off = getenv("MACPORT_P2P");
		a = (compat_OnlineMode() != 0 || compat_OnlineFreemode() != 0) && !(off && !strcmp(off, "0"));	// batch 159: the local GTA Online too
		int expected = -1;
		s_active.compare_exchange_strong(expected, a);
		a = s_active.load();
	}
	return a;
}

COMPAT_EXPORT unsigned compat_P2pVirtualIp(void)
{
	if (compat_P2pActive() != 1)
		return 0;
	Lock();
	EnsureNode();
	const uint32_t vip = S.vip;
	Unlock();
	return vip;
}

COMPAT_EXPORT int compat_P2pAttach(unsigned short port)
{
	int sv[2];
	if (socketpair(AF_UNIX, SOCK_DGRAM, 0, sv))
		return -1;
	const int on = 1, big = 1 << 20;	// AF_UNIX datagram sockets keep 4 KB by default: a few packets
	for (int fd : sv)
	{
		setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &big, sizeof(big));
		setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &big, sizeof(big));
		setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));
	}
	fcntl(sv[1], F_SETFL, fcntl(sv[1], F_GETFL) | O_NONBLOCK);
	Lock();
	EnsureNode();
	S.gamePort = port ? port : 6672;
	for (size_t i = 0; i < S.sockets.size(); i++)
		if (S.sockets[i].port == S.gamePort)	// rebound: the old pair goes
		{
			close(S.sockets[i].myFd);
			S.sockets.erase(S.sockets.begin() + (long)i);
			break;
		}
	S.sockets.push_back({S.gamePort, sv[0], sv[1]});
	EnsureThread();
	const uint32_t vip = S.vip;
	const uint16_t udp = S.port;
	Unlock();
	P2PLOG("the game's socket: %s:%u on the players' virtual LAN; UDP %u to the internet\n", VipStr(vip).c_str(), port ? port : 6672, udp);
	return sv[0];
}

COMPAT_EXPORT void compat_P2pDetach(int fd)
{
	Lock();
	for (size_t i = 0; i < S.sockets.size(); i++)
		if (S.sockets[i].gameFd == fd)
		{
			close(S.sockets[i].myFd);
			S.sockets.erase(S.sockets.begin() + (long)i);
			break;
		}
	Unlock();
	close(fd);
}

COMPAT_EXPORT int compat_P2pSend(unsigned short fromPort, unsigned ip, unsigned short port, const void *data, unsigned len)
{
	if (len > 1300)
		return 0;
	Lock();
	const uint32_t now = Now();
	Peer *p = ByVip(ip);
	Peer *via = p && p->best >= 0 ? p : NULL;
	if (!via && S.role == R_MEMBER)
	{
		Peer *hub = Hub();
		if (hub && hub->best >= 0 && hub != p)
		{
			via = hub;	// the host passes it on
			if (!p && Since(S.connectMs, now, 2000))
			{
				SendSimple(*hub, M_CONNECT, ip, true);	// and introduces the two
				S.connectMs = now;
			}
		}
	}
	if (via)
		SendData(*via, S.vip, ip, fromPort, port, data, len);
	Unlock();
	return 1;	// UDP: a packet with no way yet is lost, as on a network
}

COMPAT_EXPORT int compat_P2pJoin(const char *target)
{
	std::string code;
	std::vector<Cand> addrs;
	if (!ParseTarget(target, &code, &addrs))
		return 0;
	Lock();
	const uint32_t now = Now();
	Leave(now);
	StartSession(code, R_MEMBER, now);
	S.join = J_LOOKING;
	S.joinMs = now;
	// 2026-10-31: an invite's server (the host's) is this session's; the player's own otherwise
	size_t direct = 0;
	for (const Cand &c : addrs)
		if (c.kind == C_SERVER)
		{
			if (c.a != S.srv.a)
			{
				S.srv.session = c.a;
				S.srv.state = SS_ASKING;
				S.srv.tries = 0;
			}
		}
		else if (!S.noInviteAddrs && AddProbe(c.a, c.kind, now, 75000, 300))
			direct++;
	S.hostAddrs = direct > 0;
	S.joinLog.clear();
	S.joinLogMs = now;
	JoinNote(now, "looking for session %s: %zu of its host's address%s in the invite, then %sthis network (Bonjour) and the internet (BitTorrent's DHT)",
	         p2p_pretty_code(code).c_str(), direct, direct == 1 ? "" : "es",
	         ServerAddr().Valid() ? ("the server " + ServerAddr().Str() + ", ").c_str() : "");
	// 2026-11-03: the server's operator took this device out of that session lately
	if (code == S.removedRoom && (S.removedForGood || !Reached(S.removedUntilMs, now)))
		Fail(S.removedText);
	Unlock();
	return 1;
}

COMPAT_EXPORT void compat_P2pLeave(void)
{
	Lock();
	Leave(Now());
	Unlock();
}

// 2026-10-30: the joining log for the game (its own steps: the game's join, its answer) and the trainer
COMPAT_EXPORT void compat_P2pJoinNote(const char *text, int restart)
{
	Lock();
	const uint32_t now = Now();
	if (restart)	// a join that doesn't go through here (an invite on the same network, MACPORT_P2P=0): a new log
	{
		S.joinLog.clear();
		S.joinLogMs = now;
	}
	JoinNote(now, "%s", text);
	Unlock();
}
std::vector<std::string> p2p_join_log()
{
	Lock();
	std::vector<std::string> log = S.joinLog;
	Unlock();
	return log;
}

COMPAT_EXPORT int compat_P2pJoinStatus(char *info, unsigned len)
{
	Lock();
	int r = 0;
	if (S.role == R_MEMBER && S.join == J_READY)
	{
		strlcpy(info, S.gameInfo.c_str(), len);
		r = 1;
	}
	else if (S.role == R_MEMBER && S.join == J_HOST_IT)	// 2026-11-01: the game hosts the server's session (its code)
	{
		strlcpy(info, S.code.c_str(), len);
		r = 2;
	}
	else if (S.join == J_FAILED || S.role != R_MEMBER)
	{
		strlcpy(info, S.join == J_FAILED ? S.why.c_str() : "Not joining a session.", len);
		r = -1;
	}
	Unlock();
	return r;
}

// 2026-11-01: the community server's own session, when the game was in it last: where to go back in (the game asks when
// it dropped out of the session without the player leaving: its host left and the game couldn't hand the session on)
COMPAT_EXPORT int compat_P2pRoomTarget(char *target, unsigned len)
{
	Lock();
	const std::string room = S.lastRoom;
	Unlock();
	if (room.empty())
		return 0;
	strlcpy(target, p2p_server_target(room).c_str(), len);
	return 1;
}
