// GTA Online sandbox (2026-10-29): what the game (batch 99, cheat.cpp + macport_online.cpp) and libgtacompat
// (online.mm: the files, the launcher's GTA Online page, the creator panel, the trainer's Online page) share.
// Plain C: the game never sees Apple headers.
#pragma once
#ifdef __cplusplus
extern "C" {
#endif

// An Online character, as the creator makes it and Documents/Rockstar Games/GTA V/Online/character.json keeps it.
// Clothes and hair are kept as the game syncs them in sessions: the DLC pack's name hash (0: the base game) and the
// item's number inside that pack, so a character survives mods being added or taken out (a missing pack's item reads
// as the default one) and looks the same on a device whose packs differ.
#define MPO_FEATURES 20		// SET_PED_MICRO_MORPH: nose width ... neck thickness
#define MPO_OVERLAYS 13		// SET_PED_HEAD_OVERLAY: blemishes, facial hair, eyebrows, ageing, makeup, blush, complexion,
							// sun damage, lipstick, moles/freckles, chest hair, body blemishes, more body blemishes
#define MPO_COMPONENTS 12	// head, beard/mask, hair, torso, legs, hands/bag, feet, teeth/scarf, undershirt, armour, decals, tops
#define MPO_PROPS 9			// hat, glasses, ears, -, -, -, watch, bracelet, -
typedef struct MacportOnlineItem { unsigned dlc; int index, texture, palette; } MacportOnlineItem;	// index -1: none (props)
typedef struct MacportOnlineOverlay { int index; float opacity; int colour, colour2; } MacportOnlineOverlay;	// index 255: none
typedef struct MacportOnlineChar {
	int valid;				// 0: no character yet (the creator comes first)
	int female;				// mp_f_freemode_01, else mp_m_freemode_01
	char name[32];
	int mother, father;		// the parents' heads (SET_PED_HEAD_BLEND_DATA)
	float resemblance;		// 0 the mother .. 1 the father (shape)
	float skinTone;			// 0 the mother .. 1 the father (skin)
	float features[MPO_FEATURES];	// -1 .. 1
	int eyeColour;
	int hairColour, hairHighlight;
	MacportOnlineOverlay overlays[MPO_OVERLAYS];
	MacportOnlineItem comps[MPO_COMPONENTS];
	MacportOnlineItem props[MPO_PROPS];
	float x, y, z, heading;	// where the character was last (0, 0, 0: the default spawn)
} MacportOnlineChar;

// 0 story mode, 1 sandbox alone, 2 sandbox hosting a session, 3 sandbox joining one
int compat_OnlineMode(void);
int compat_OnlineFreemode(void);	// batch 159: GTA Online's own scripts (MACPORT_ONLINE=freemode), the profile signed in
const char *compat_OnlineFreemodeJoinTarget(void);	// batch 159: a friend's session to join (MACPORT_ONLINE=freemode-join:<code>), "" to host
void compat_SetOnlineFreemode(const char *joinTarget);	// batch 159: the launcher's GTA Online (local), hosting (NULL) or joining
const char *compat_OnlineJoinTarget(void);	// mode 3: the invite or a nearby session's address
bool compat_OnlineProfile(unsigned long long *id, char *name, unsigned nameLen);	// the signed-in sandbox profile

// The character file; save also writes the position
int compat_OnlineLoadCharacter(MacportOnlineChar *out);	// 1 if there is one
void compat_OnlineSaveCharacter(const MacportOnlineChar *in);
// 2026-11-02 (game batch 121): the trainer's Outfits (Online/outfits.json): a look saved from the character, as text the
// game writes and reads back: "c<slot>=<pack>:<item>:<texture>:<palette> ... p<anchor>=<pack>:<item>:<texture> ...
// h=<hair colour>:<highlight>" (the items as the character file keeps them: pack name hash in hex, 0 the base game)
void compat_OnlineSaveOutfit(int female, const char *look);
// ... and the colour of the player's name over them in a session (0 white, red, orange, yellow, green, blue, purple, 7 pink)
int compat_OnlineNameColour(void);

// The creator (game: the camera and the ped; compat: the panel). The game opens it with the current character (a
// default one the first time); the panel's changes come back through Take (1 when changed since the last call);
// Done says it was saved (1) or left without saving (2). View: 0 the whole body, 1 the face, 2 the upper body;
// turn: degrees the player turned the character by since the last call; panel: how much of the screen's width the
// panel covers from the left (the camera puts the character in the rest).
void compat_OnlineCreatorOpen(const MacportOnlineChar *current, int firstTime);
int compat_OnlineCreatorTake(MacportOnlineChar *out);
int compat_OnlineCreatorDone(void);
int compat_OnlineCreatorView(float *turn, float *panel);
int compat_OnlineCreatorAtStart(void);	// the launcher's Edit your character: the creator first, then the world
// The game's counts for the creator's lists (global numbers): drawables and props per slot, head overlay styles,
// hair and make-up colours; textures: the textures of the items being worn, after each change
void compat_OnlineSetCounts(int female, const int *drawables, const int *props, const int *overlays, int hairColours, int makeupColours);
void compat_OnlineSetTextures(const int *compTextures, const int *propTextures);
// The clothes by name (game batch 100): the items this device has for the model, named as GTA Online's shops name
// them, a line each: "<slot>\t<drawable>\t<texture>\t<pack>\t<name>" (slots 0..11 components, 12..20 props; global
// numbers; pack "" the base game, else the DLC pack's part of its name, "beach")
void compat_OnlineSetApparel(int female, const char *items, unsigned length);

// The router (NAT-PMP / PCP / UPnP): the game's UDP port opened; 1 open (external ip in host order and port), 0 none,
// -1 waiting. The first call with a port starts it.
int compat_OnlinePublicAddress(unsigned short internalPort, unsigned *ip, unsigned short *port);

// The session, for the trainer's Online page and the launcher: a text the game writes (state, invite, players)
void compat_OnlineSetSessionInfo(const char *info);
const char *compat_OnlineTakeCommand(void);	// "host", "leave", "kick <id>", "creator", ... or NULL

// Players on other networks (batch 103, p2p.cpp). In the sandbox the game's socket goes through libgtacompat, which
// gives each device an address on a virtual LAN (10.x.y.z) and carries the packets between devices over the
// internet, directly through both NATs or through the host's device. Story mode never uses it (Active 0).
int compat_P2pActive(void);
unsigned compat_P2pVirtualIp(void);			// this device's virtual address, host order; 0 outside the sandbox
int compat_P2pAttach(unsigned short port);	// the game's socket: an end of a local pair (each packet: the sender's
void compat_P2pDetach(int fd);				// virtual IPv4 address, its port and 2 spare bytes, then the data)
int compat_P2pSend(unsigned short fromPort, unsigned ip, unsigned short port, const void *data, unsigned len);	// from the game socket on fromPort
// Joining: a session code, an invite or a message with one (0: neither in it). Then Status: 0 while it finds the host,
// 1 when the host's session info (rlSessionInfo::ToString) is in info, -1 when it couldn't (why, in info), 2 (2026-11-01)
// when nobody hosts the community server's own session and the server named this game its host (its code in info). Leave stops.
int compat_P2pJoin(const char *target);
int compat_P2pJoinStatus(char *info, unsigned len);
int compat_P2pRoomTarget(char *target, unsigned len);	// 2026-11-01: the server's own session to go back into, 1 if any
// 2026-10-30: a line in the joining log the trainer's GTA Online page shows (the game's own steps: its join and the host
// game's answer); restart: a join that didn't start in compat_P2pJoin, a new log
void compat_P2pJoinNote(const char *text, int restart);
void compat_P2pLeave(void);

#ifdef __cplusplus
}
#endif
