// The touch controls' trainer (iOS): opened with "Trainer" in the pause menu (touchpad.mm). Pages of what Script Hook
// V's Native Trainer offers (player, teleports, skins, vehicles and a spawner, weapons, world, time, weather) plus the
// PC's cheat codes. The game takes everything on its update thread once it runs again (game batch 78, cheat.cpp):
// - a trainer command ("spawn adder", "time +") or switch (god mode, super jump, ...) is done by the game itself with
//   the natives a script would call;
// - a cheat goes in as if typed into the PC's cheat console, so cheat_controller.sc applies it with its own message and
//   rules (some missions block cheats; like on PC, they keep achievements off for the session).
// Switches stay on until switched off or the app closes.
// 2026-10-28: on the Mac too. The pages, the queues and the game's lists below are shared; the UIKit screens are iOS's
// (and the Catalyst harnesses'), the Mac's panel over the game window is cheatmenu_mac.mm, included at the end.
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#else
#import <AppKit/AppKit.h>
#endif
#include <algorithm>
#include <atomic>
#include <deque>
#include <initializer_list>
#include <map>
#include <os/lock.h>
#include <string>
#include <vector>

#if TARGET_OS_IPHONE
#include "modhost.h"
#include "padfocus.h"
#endif
#include "paths.h"	// 2026-11-06 (game batch 140): compat::DataDir(), for the mods the game reads (both platforms)

// Mirrors cheat.cpp (batch 78)
enum : unsigned long long {
	TR_GOD = 1ull << 0, TR_NEVER_WANTED = 1ull << 1, TR_INFINITE_AMMO = 1ull << 2, TR_POLICE_IGNORE = 1ull << 3,
	TR_UNLIMITED_ABILITY = 1ull << 4, TR_NOISELESS = 1ull << 5, TR_FAST_RUN = 1ull << 6, TR_FAST_SWIM = 1ull << 7,
	TR_SUPER_JUMP = 1ull << 8, TR_NO_RELOAD = 1ull << 9, TR_FIRE_AMMO = 1ull << 10, TR_EXPLOSIVE_AMMO = 1ull << 11,
	TR_EXPLOSIVE_MELEE = 1ull << 12, TR_VEH_INVINCIBLE = 1ull << 13, TR_VEH_TYRES = 1ull << 14, TR_SEATBELT = 1ull << 15,
	TR_VEH_POWER = 1ull << 16, TR_SPAWN_OUTSIDE = 1ull << 17, TR_MOON_GRAVITY = 1ull << 18, TR_NO_COPS = 1ull << 19,
	TR_BLACKOUT = 1ull << 20, TR_SLOWMO = 1ull << 21, TR_FREEZE_TIME = 1ull << 22, TR_SYNC_TIME = 1ull << 23,
	TR_KEEP_WEATHER = 1ull << 24, TR_HIDE_HUD = 1ull << 25,
	TR_PASSIVE = 1ull << 26,	// 2026-10-31 (game batch 107): GTA Online's passive mode
	// 2026-11-07 (game batch 146, macport_powers.cpp): the Bodyguards page's switches, the Super powers page's new ones
	TR_GUARDS_ON_FOOT = 1ull << 27, TR_GUARDS_GOD = 1ull << 28, TR_DASH = 1ull << 29, TR_SUPER_PUNCH = 1ull << 30,
	TR_TELEKINESIS = 1ull << 31,
	TR_FLIGHT = 1ull << 32,	// 2026-11-13 (game batch 153): Super powers' Flight
	TR_GUARDS_CONVOY = 1ull << 33,	// batch 157: Bodyguards' escort car for the ones who don't fit
	TR_EMOTE_HOLD = 1ull << 34,	// batch 169: emotes with a bodyguard stop at their moment for a photo (macport_powers.cpp)
};

static os_unfair_lock s_lock = OS_UNFAIR_LOCK_INIT;
static std::deque<std::string> s_cheats, s_commands;
static unsigned long long s_toggles;
static std::string s_vehicles;	// 2026-10-25 (game batch 84): every vehicle the game has, "" until it sent them
static std::string s_interiors;	// 2026-10-25 (game batch 85): every interior the game has, "" until it sent them
static std::string s_peds;	// 2026-10-27 (game batch 95): the mods folder's characters, "" until the game sent them
static std::string s_vehmods;	// 2026-10-29 (game batch 101): the vehicle the player is in, its slots and parts; "" on foot
static std::map<std::string, int> s_modPending;	// ... picks the game hasn't applied yet ("mod 11", "toggle 18", "tint")
static std::string s_clothes;	// 2026-10-30 (game batch 104): what the player's character can wear and wears
static std::map<std::string, int> s_clothesPending;	// ... picks the game hasn't applied yet ("comp 11", "tex 11", "prop 0")
static std::string s_weapon;	// 2026-10-30 (game batch 105): the weapon in the player's hands, its attachments and tints
static std::map<std::string, int> s_weaponPending;	// ... picks the game hasn't applied yet ("comp <hash>", "tint")
// 2026-11-05 (game batch 135): the car presets marked for the spawner, by model (PresetsChanged keeps it), and the model
// the spawner last asked for (its description brings the preset on, SpawnPresetFor)
static std::map<uint32_t, std::string> s_spawnPresets;
static uint32_t s_spawnModel;
static double s_spawnTime;
static double PresetNow() { return CFAbsoluteTimeGetCurrent(); }
static void LoadPresetsOnce(void);	// the Upgrades page's presets (below)
// the game's model hash for a name (rage's atStringHash: one-at-a-time over the lower-case name)
static uint32_t ModelHash(const char *name)
{
	uint32_t h = 0;
	for (const char *p = name; *p && *p != ' '; p++)
	{
		h += (uint8_t)tolower((unsigned char)*p);
		h += h << 10;
		h ^= h >> 6;
	}
	h += h << 3;
	h ^= h >> 11;
	h += h << 15;
	return h;
}

// the next of a queue, kept until the next call (the game reads it straight away, on the one thread that calls this)
static const char *Take(std::deque<std::string> &queue, std::string &current)
{
	os_unfair_lock_lock(&s_lock);
	const bool any = !queue.empty();
	if (any)
	{
		current = queue.front();
		queue.pop_front();
	}
	os_unfair_lock_unlock(&s_lock);
	return any ? current.c_str() : NULL;
}
extern "C" __attribute__((visibility("default"))) const char *compat_TakeCheat(void)
{
	static std::string s_current;
	return Take(s_cheats, s_current);
}
extern "C" __attribute__((visibility("default"))) const char *compat_TakeTrainerCommand(void)
{
	static std::string s_current;
	const char *command = Take(s_commands, s_current);
	if (command && !strncmp(command, "spawn ", 6))	// 2026-11-05: a car whose preset is marked for the spawner gets it
	{
		LoadPresetsOnce();
		os_unfair_lock_lock(&s_lock);
		s_spawnModel = ModelHash(command + 6);
		s_spawnTime = PresetNow();
		os_unfair_lock_unlock(&s_lock);
	}
	return command;
}
// 2026-11-07: a command from elsewhere in libgtacompat, as if from the trainer (user32_uikit.mm: "online notice <text>", a
// line in the game's feed, in story mode as in the sandbox)
extern "C" void compat_TrainerQueueCommand(const char *command)
{
	if (!command || !command[0]) return;
	os_unfair_lock_lock(&s_lock);
	s_commands.push_back(command);
	os_unfair_lock_unlock(&s_lock);
}
// ---- story mode's switches kept (2026-11-02, the user: "remember trainer config (singleplayer only) - what stays enabled
// (god mode, never wanted etc)"): the switches on in story mode are in Documents/Rockstar Games/GTA V/trainer_switches.json
// and on again at its next start. A GTA Online start has none on and keeps none (its passive mode included): the mode
// is the launcher's pick, made before the game asks for the switches the first time.
extern "C" int compat_OnlineMode(void);
static NSString *const kSwitchNames[] = {	// by TR_* bit
	@"god", @"neverWanted", @"infiniteAmmo", @"policeIgnore", @"unlimitedAbility", @"silent", @"fastRun", @"fastSwim",
	@"superJump", @"noReload", @"fireBullets", @"explosiveBullets", @"explosivePunches", @"invincibleVehicle",
	@"tyresCantBurst", @"seatBelt", @"enginePower", @"stayOutsideNewVehicles", @"moonGravity", @"noPoliceCars",
	@"blackout", @"slowMotion", @"freezeTime", @"followDeviceClock", @"keepWeather", @"hideHud",
	@"",	// passive mode: GTA Online's, never kept
	@"guardsOnFoot", @"invincibleGuards", @"dash", @"superPunch", @"telekinesis",	// 2026-11-07 (game batch 146)
};
static NSString *SwitchesPath(void)
{
	return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/Rockstar Games/GTA V/trainer_switches.json"];
}
static void KeepSwitches(unsigned long long on)
{
	NSMutableArray<NSString *> *names = [NSMutableArray array];
	for (size_t i = 0; i < sizeof(kSwitchNames) / sizeof(kSwitchNames[0]); i++)
		if ((on & (1ull << i)) && kSwitchNames[i].length) [names addObject:kSwitchNames[i]];
	[NSFileManager.defaultManager createDirectoryAtPath:SwitchesPath().stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
	[[NSJSONSerialization dataWithJSONObject:@{ @"switches": names } options:NSJSONWritingPrettyPrinted error:nil] writeToFile:SwitchesPath() atomically:YES];
}
static void LoadSwitchesOnce(void)
{
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		if (compat_OnlineMode() != 0) return;
		@autoreleasepool {	// the game's thread asks first
			NSDictionary *d = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:SwitchesPath()] ?: [NSData data] options:0 error:nil];
			if (![d isKindOfClass:NSDictionary.class] || ![d[@"switches"] isKindOfClass:NSArray.class]) return;
			unsigned long long kept = 0;
			for (size_t i = 0; i < sizeof(kSwitchNames) / sizeof(kSwitchNames[0]); i++)
				if (kSwitchNames[i].length && [d[@"switches"] containsObject:kSwitchNames[i]]) kept |= 1ull << i;
			os_unfair_lock_lock(&s_lock);
			s_toggles |= kept;
			os_unfair_lock_unlock(&s_lock);
			fprintf(stderr, "[trainer] story mode's switches kept from last time: 0x%llx\n", kept);
		}
	});
}
// A switch flipped in either trainer (the Mac's too: cheatmenu_mac.mm), kept when it's story mode
static void SetSwitch(unsigned long long bit, bool on)
{
	LoadSwitchesOnce();
	os_unfair_lock_lock(&s_lock);
	if (on) s_toggles |= bit;
	else s_toggles &= ~bit;
	const unsigned long long now = s_toggles;
	os_unfair_lock_unlock(&s_lock);
	if (compat_OnlineMode() == 0) KeepSwitches(now);
}
extern "C" __attribute__((visibility("default"))) unsigned long long compat_TrainerToggles(void)
{
	LoadSwitchesOnce();
	os_unfair_lock_lock(&s_lock);
	const unsigned long long t = s_toggles;
	os_unfair_lock_unlock(&s_lock);
	return t;
}
#if !TARGET_OS_IPHONE
static void CMMacWorldReady(void);	// cheatmenu_mac.mm: the note about the trainer's key
#endif
// The game's vehicles for the spawner (cheat.cpp MacportVehicleList, once the player is in the world): one line a model,
// "model<TAB>name<TAB>make<TAB>class<TAB>pack" (game batch 92: pack, the mods folder's add-on pack it's from, else empty)
extern "C" __attribute__((visibility("default"))) void compat_SetTrainerVehicles(const char *list)
{
	os_unfair_lock_lock(&s_lock);
	s_vehicles = list ? list : "";
	os_unfair_lock_unlock(&s_lock);
#if !TARGET_OS_IPHONE
	CMMacWorldReady();
#endif
}
// The game's interiors for the teleports (cheat.cpp MacportInteriorList, with the vehicles): one line an interior,
// "index<TAB>model<TAB>zone<TAB>flags<TAB>map file"
extern "C" __attribute__((visibility("default"))) void compat_SetTrainerInteriors(const char *list)
{
	os_unfair_lock_lock(&s_lock);
	s_interiors = list ? list : "";
	os_unfair_lock_unlock(&s_lock);
}
// The vehicle the player is in for the Upgrades page (game batch 101, macport_vehmods.cpp: its lines), sent when the
// player gets in, after each pick and every few seconds; the picks it shows are the game's own from then on
extern "C" __attribute__((visibility("default"))) void compat_SetTrainerVehicleMods(const char *list)
{
	os_unfair_lock_lock(&s_lock);
	s_vehmods = list ? list : "";
	s_modPending.clear();
	// 2026-11-05 (game batch 135): the car the spawner just made (its `preset` line names the model), with a preset marked
	// for the spawner: on it goes, once
	const char *line = list ? strstr(list, "\npreset\t") : NULL;
	if (line && s_spawnModel && PresetNow() - s_spawnTime < 20)
	{
		const uint32_t model = (uint32_t)strtoul(line + 8, NULL, 10);
		auto it = s_spawnPresets.find(model);
		if (model == s_spawnModel)
		{
			if (it != s_spawnPresets.end()) s_commands.push_back("vpreset " + it->second);
			s_spawnModel = 0;
		}
	}
	os_unfair_lock_unlock(&s_lock);
}
// What the player's character can wear for the Clothes pages (game batch 104, macport_wardrobe.cpp: its lines), sent when
// the character changes, after each pick and when it changed otherwise
extern "C" __attribute__((visibility("default"))) void compat_SetTrainerClothes(const char *list)
{
	os_unfair_lock_lock(&s_lock);
	s_clothes = list ? list : "";
	s_clothesPending.clear();
	os_unfair_lock_unlock(&s_lock);
}
// The weapon in the player's hands for the Attachments pages (game batch 105, macport_armoury.cpp: its lines), sent when
// it changes and after each pick
extern "C" __attribute__((visibility("default"))) void compat_SetTrainerWeapon(const char *list)
{
	os_unfair_lock_lock(&s_lock);
	s_weapon = list ? list : "";
	s_weaponPending.clear();
	os_unfair_lock_unlock(&s_lock);
}
// The add-on characters for the skins (cheat.cpp MacportAddonPedList, with the vehicles): one line a ped, "model<TAB>pack"
// batch 157 (2026-11-19, a tester's "Individual Squad Management" with a mock-up): the bodyguards with the player now
// (game macport_powers.cpp MacportSendGuardList), a line each: id, name, model, health %, god mode, stance, weapon, where
static std::string s_guards;
extern "C" __attribute__((visibility("default"))) void compat_SetTrainerGuards(const char *list)
{
	os_unfair_lock_lock(&s_lock);
	s_guards = list ? list : "";
	os_unfair_lock_unlock(&s_lock);
}
static std::string GuardsText()
{
	os_unfair_lock_lock(&s_lock);
	const std::string text = s_guards;
	os_unfair_lock_unlock(&s_lock);
	return text;
}
extern "C" __attribute__((visibility("default"))) void compat_SetTrainerPeds(const char *list)
{
	os_unfair_lock_lock(&s_lock);
	s_peds = list ? list : "";
	os_unfair_lock_unlock(&s_lock);
}

// ---------------------------------------------------------------- the pages
enum ItemKind { ITEM_PAGE, ITEM_COMMAND, ITEM_TOGGLE, ITEM_CHEAT };
struct Item { const char *title; const char *detail; ItemKind kind; const char *code; unsigned long long bit; int page; const char *symbol; };
struct Section { const char *title; const char *footer; std::initializer_list<Item> items; };
struct Page { const char *title; std::initializer_list<Section> sections; };
enum { PAGE_ROOT, PAGE_PLAYER, PAGE_TELEPORT, PAGE_SKINS, PAGE_VEHICLE, PAGE_SPAWN, PAGE_WEAPONS, PAGE_WORLD, PAGE_TIME,
       PAGE_WEATHER, PAGE_CHEATS, PAGE_ONLINE, PAGE_MODS, PAGE_JOBS, PAGE_WORK, PAGE_GUARDS, PAGE_POWERS,
       PAGE_INTERACT,	// batch 157: the interaction menu (game macport_interact.cpp MACPORT_PAGE_INTERACT, touchpad.mm kTrainerPageInteract: 17)
       PAGE_COUNT };
// GTA VI's Play started this game (the launchers set MACPORT_GTA6 to its Installed folder)
static bool Gta6Playing()
{
	const char *e = getenv("MACPORT_GTA6");
	return e && e[0] && strcmp(e, "0");
}
// 2026-11-08 (the user's list: "gta online trainer content should not be in the gta vi trainer at all"): GTA VI's sandbox is built on
// GTA Online's (compat_OnlineMode() != 0), so its trainer had the session, invite, players, Work, Jobs, the Online character's bodyguard
// and the apartments: none of it now. Rows left out, words that mention it taken out.
static bool Gta6HidesItem(const Item &item)
{
	if (item.kind == ITEM_PAGE && (item.page == PAGE_ONLINE || item.page == PAGE_WORK || item.page == PAGE_JOBS)) return true;
	return item.kind == ITEM_COMMAND && item.code && !strncmp(item.code, "guard online", 12);	// 2026-11-13: online_m, online_f too
}
// game batch 172 (the user, 23 Nov: "disable some of the modmenu things in online (the game breaking and griefing things mostly).
// keep spawner, bodyguards, money"): in GTA Online (Rockstar's own scripts) the trainer leaves out what griefs other players or
// breaks the game: Super powers, Skins, Cheat codes; special bullets and punches, infinite ammo, no reloading, every weapon at once;
// healing, never wanted and lowering the wanted level, NPCs ignoring you, silent, fast run and swim, super jump; the invincible,
// burst-proof and boosted vehicle; moon gravity, no police cars, slow motion, clearing the area. The vehicle spawner, Bodyguards
// and money stay, with the rest (the GTA Online page, Interaction, clothes, things in hand, the vehicle's repair and upgrades,
// teleports, time, weather, the HUD). God mode keeps its rule (game batch 136: while alone in the session). The game turns them
// down too (macport_online.cpp MacportOnlineBarsCommand, s_uMacportOnlineBarredToggles): the two lists alike.
extern "C" int compat_OnlineFreemode(void);	// online.mm (online.h comes in further down)
static const unsigned long long kOnlineBarredToggles = TR_NEVER_WANTED | TR_INFINITE_AMMO | TR_POLICE_IGNORE | TR_UNLIMITED_ABILITY |
	TR_NOISELESS | TR_FAST_RUN | TR_FAST_SWIM | TR_SUPER_JUMP | TR_NO_RELOAD | TR_FIRE_AMMO | TR_EXPLOSIVE_AMMO | TR_EXPLOSIVE_MELEE |
	TR_VEH_INVINCIBLE | TR_VEH_TYRES | TR_VEH_POWER | TR_MOON_GRAVITY | TR_NO_COPS | TR_SLOWMO | TR_DASH | TR_SUPER_PUNCH |
	TR_TELEKINESIS | TR_FLIGHT;
static bool OnlineBarsCommand(const char *code)
{
	if (!code) return false;
	for (const char *p : { "power ", "skin ", "cheat " })
		if (!strncmp(code, p, strlen(p))) return true;
	for (const char *c : { "weapons", "weapons full", "heal", "wanted -", "wanted 0", "clear" })
		if (!strcmp(code, c)) return true;
	return false;
}
static bool OnlineHidesItem(const Item &item)
{
	if (!compat_OnlineFreemode()) return false;
	switch (item.kind)
	{
	case ITEM_PAGE: return item.page == PAGE_POWERS || item.page == PAGE_SKINS || item.page == PAGE_CHEATS;
	case ITEM_TOGGLE: return (item.bit & kOnlineBarredToggles) != 0;
	case ITEM_COMMAND: return OnlineBarsCommand(item.code);
	case ITEM_CHEAT: return true;
	}
	return false;
}
// ... and the main menu's words for the pages that lose rows there
static const char *OnlineDetail(const Item &item)
{
	if (item.kind != ITEM_PAGE || !compat_OnlineFreemode()) return NULL;
	switch (item.page)
	{
	case PAGE_PLAYER: return "Money, wanted level, clothes, things in your hands";
	case PAGE_WEAPONS: return "Attachments and tint for the weapon in your hands";
	case PAGE_WORLD: return "Blackout, HUD, radio";
	case PAGE_VEHICLE: return "Repair, upgrades, paint, seat belt";
	}
	return NULL;
}
static NSString *Gta6Clean(NSString *text)
{
	if (![text containsString:@"GTA Online"]) return text;
	const NSRange dot = [text rangeOfString:@" · in GTA Online"];
	if (dot.location != NSNotFound) return [text substringToIndex:dot.location];
	NSMutableArray<NSString *> *kept = [NSMutableArray array];
	for (NSString *sentence in [text componentsSeparatedByString:@". "])
		if (![sentence containsString:@"GTA Online"]) [kept addObject:sentence];
	NSString *out = [kept componentsJoinedByString:@". "];
	return out.length ? ([out hasSuffix:@"."] ? out : [out stringByAppendingString:@"."]) : nil;
}
// Pages made from the game's lists (2026-10-29), past PAGE_COUNT: a mod slot's parts (+ its type), the other choices of
// the Upgrades page, a kind of GTA Online job (+ JOB_*)
enum { PAGE_MODSLOT = 1000, PAGE_MODWHEELS = 1100, PAGE_MODTINT, PAGE_MODPLATE, PAGE_MODPAINT1, PAGE_MODPAINT2, PAGE_MODLIVERY,
       PAGE_JOBLIST = 1200 };
// 2026-10-30: the Clothes pages (game batch 104): the character's slots, a component's items (+ its number), a prop's (+ its anchor)
enum { PAGE_CLOTHES = 1300, PAGE_CLOTHSLOT = 1400, PAGE_CLOTHPROP = 1450, PAGE_CLOTHEND = 1470 };
// 2026-10-30: the Attachments pages (game batch 105): the weapon in hand, its tints, an attach point's parts (+ its number)
enum { PAGE_ARMOURY = 1500, PAGE_ARMOURYTINT, PAGE_ARMOURYPOINT = 1510, PAGE_ARMOURYEND = 1530 };
// 2026-11-02 (game batch 121): the Online character's saved looks, the colour of its name
enum { PAGE_OUTFITS = 1600, PAGE_NAMECOLOUR, PAGE_WEAPONRULES /* batch 153: the kinds of weapons in sessions */ };

#define TOGGLE(title, detail, bit) { title, detail, ITEM_TOGGLE, NULL, bit, 0, NULL }
#define COMMAND(title, detail, code) { title, detail, ITEM_COMMAND, code, 0, 0, NULL }
#define CHEAT(title, detail, code) { title, detail, ITEM_CHEAT, code, 0, 0, NULL }
#define PAGE(title, detail, page, symbol) { title, detail, ITEM_PAGE, NULL, 0, page, symbol }
#define SPAWN(title, model) { title, NULL, ITEM_COMMAND, "spawn " model, 0, 0, NULL }
#define SKIN(title, model) { title, NULL, ITEM_COMMAND, "skin " model, 0, 0, NULL }

// in PAGE_* order
static const Page kPages[] = {
	{ "Trainer", {
#if TARGET_OS_IPHONE
		{ NULL, "Picks apply when you go back to the game.", {
#else
		{ NULL, "Picks apply straight away, or when you go back to the game from its pause menu.", {
#endif
			PAGE("GTA Online", "Your session, the invite, players, your character", PAGE_ONLINE, "globe"),	// 2026-10-29
			PAGE("Interaction", "Actions, dances, walk style, mood, your vehicle, quick GPS", PAGE_INTERACT, "hand.wave.fill"),	// batch 157
			PAGE("Player", "God mode, wanted level, money, super jump", PAGE_PLAYER, "figure.run"),
			PAGE("Bodyguards", "People who follow you, fight for you and ride with you", PAGE_GUARDS, "person.2.fill"),	// 2026-11-07
			PAGE("Super powers", "Dash, super punch, telekinesis, shockwave", PAGE_POWERS, "bolt.fill"),	// 2026-11-07
			PAGE("Teleport", "Waypoint and places around the map", PAGE_TELEPORT, "location.fill"),
			PAGE("Skins", "Play as someone (or something) else", PAGE_SKINS, "person.crop.circle"),
			PAGE("Vehicle", "Repair, upgrades, invincibility", PAGE_VEHICLE, "car.fill"),
			PAGE("Spawn a vehicle", "Cars, bikes, helicopters, planes, boats", PAGE_SPAWN, "plus.circle.fill"),
			PAGE("Weapons", "All weapons, infinite ammo, special bullets", PAGE_WEAPONS, "scope"),
			PAGE("World", "Gravity, police, blackout, slow motion, HUD", PAGE_WORLD, "globe.americas.fill"),
			PAGE("Time", "Set the clock, freeze it", PAGE_TIME, "clock.fill"),
			PAGE("Weather", "Sun, rain, fog, snow", PAGE_WEATHER, "cloud.sun.fill"),
			PAGE("Cheat codes", "The PC's codes, as typed into its cheat console", PAGE_CHEATS, "keyboard"),
		} },
	} },
	{ "Player", {
		{ "Stays on", "Until you switch it off. In story mode it's on again the next time you play.", {
			TOGGLE("God mode", "Nothing hurts you · in GTA Online only while you're alone in the session", TR_GOD),	// 2026-11-05 (game batch 136)
			TOGGLE("Never wanted", "The police lose interest at once", TR_NEVER_WANTED),
			TOGGLE("NPCs ignore you", "Police, gangs and everyone else leave you alone", TR_POLICE_IGNORE),	// batch 153
			TOGGLE("Unlimited special ability", NULL, TR_UNLIMITED_ABILITY),
			TOGGLE("Silent", "Others don't hear you", TR_NOISELESS),
			TOGGLE("Fast run", NULL, TR_FAST_RUN),
			TOGGLE("Fast swim", NULL, TR_FAST_SWIM),
			TOGGLE("Super jump", NULL, TR_SUPER_JUMP),
		} },
		{ "Do it now", NULL, {
			COMMAND("Heal and armour", NULL, "heal"),
			COMMAND("Wanted level +1", NULL, "wanted +"),
			COMMAND("Wanted level −1", NULL, "wanted -"),
			COMMAND("Clear wanted level", NULL, "wanted 0"),
			COMMAND("+ $100,000", "For the character you're playing", "money 100000"),
			COMMAND("+ $1,000,000", NULL, "money 1000000"),
			COMMAND("Default outfit", NULL, "outfit default"),
			COMMAND("Random outfit", NULL, "outfit random"),
			PAGE("Clothes", "Each piece one by one, clothes from the mods folder too", PAGE_CLOTHES, "tshirt.fill"),	// 2026-10-30
		} },
		// 2026-11-02 (game batch 121, macport_held.cpp: the user's "models to equip in hand in trainer (biefcase, coffee and
		// other possible models that will look nice)"): the game's own props, held and walked with as its people do
		{ "In your hands", "As the game's people carry them, walking about with them. Put away in a vehicle, in water or when you draw a weapon.", {
			COMMAND("Briefcase", "Held by its handle", "hold briefcase"), COMMAND("Coffee", NULL, "hold coffee"),
			COMMAND("Beer", NULL, "hold beer"), COMMAND("Bottle in a paper bag", NULL, "hold bottle"),
			COMMAND("Cigarette", NULL, "hold cigarette"), COMMAND("Joint", NULL, "hold joint"),
			COMMAND("Phone call", NULL, "hold phone"), COMMAND("Phone, texting", NULL, "hold texting"),
			COMMAND("Tablet", NULL, "hold tablet"), COMMAND("Clipboard", NULL, "hold clipboard"),
			COMMAND("Donut", NULL, "hold donut"), COMMAND("Bagel", NULL, "hold bagel"), COMMAND("Sandwich", NULL, "hold sandwich"),
			COMMAND("Nothing", "Put it away", "hold none"),
		} },
	} },
	{ "Teleport", {
		{ NULL, NULL, {
			COMMAND("Waypoint", "Set one on the map first", "teleport waypoint"),
			// 2026-11-07 (game batch 146): the prologue's state, its map loaded with you (and taken out when you're back)
			COMMAND("North Yankton", "The snowy town from the prologue: its map comes with you", "northyankton"),
#if TARGET_OS_IPHONE
			// 2026-11-13 (game batch 153, a supporter's wishlist: "one-tap waypoint teleport"): an app setting (touchpad.mm WaypointButton)
			{ "Waypoint Button on Screen", "A tap takes you to the waypoint while you play. Edit controls in the pause menu moves it.", ITEM_TOGGLE, "waypointButton", 0, 0, NULL },
#endif
		} },
		{ "Places", "A vehicle you're in comes along.", {
			COMMAND("Michael's house", "Rockford Hills", "teleport 0"), COMMAND("Franklin's house", "Vinewood Hills", "teleport 1"),
			COMMAND("Trevor's trailer", "Sandy Shores", "teleport 2"), COMMAND("Airport entrance", NULL, "teleport 3"),
			COMMAND("Airport runway", NULL, "teleport 4"), COMMAND("Elysian Island", NULL, "teleport 5"),
			COMMAND("Jetsam", "The docks", "teleport 6"), COMMAND("Strip club", "Vanilla Unicorn", "teleport 7"),
			COMMAND("El Burro Heights", NULL, "teleport 8"), COMMAND("Ferris wheel", "Del Perro Pier", "teleport 9"),
			COMMAND("Chumash", NULL, "teleport 10"), COMMAND("Wind farm", NULL, "teleport 11"),
			COMMAND("Fort Zancudo", "The military base: you'll be wanted", "teleport 12"), COMMAND("McKenzie airfield", "Grapeseed", "teleport 13"),
			COMMAND("Sandy Shores airfield", NULL, "teleport 14"), COMMAND("Mount Chiliad", "The top", "teleport 15"),
		} },
	} },
	{ "Skins", {
		{ "Story", "Switch back before you save or shop: as someone else, shops can't tell whose money it is (a cab charges the one you were), and a save made that way may not load right.", {
			SKIN("Michael", "player_zero"), SKIN("Franklin", "player_one"), SKIN("Trevor", "player_two"),
		} },
		{ "Characters", NULL, {
			SKIN("Lamar", "ig_lamardavis"), SKIN("Lester", "ig_lestercrest"), SKIN("Jimmy", "ig_jimmydisanto"),
			SKIN("Amanda", "ig_amandatownley"), SKIN("Tracey", "ig_tracydisanto"), SKIN("Wade", "ig_wade"),
			SKIN("Floyd", "ig_floyd"), SKIN("Ron", "ig_nervousron"), SKIN("Dave Norton", "ig_davenorton"),
			SKIN("Steve Haines", "ig_stevehains"), SKIN("Devin Weston", "ig_devin"), SKIN("Solomon", "ig_solomon"),
			SKIN("Tanisha", "ig_tanisha"), SKIN("Denise", "ig_denise"), SKIN("Beverly", "ig_beverly"),
		} },
		{ "People", NULL, {
			SKIN("Police officer", "s_m_y_cop_01"), SKIN("SWAT", "s_m_y_swat_01"), SKIN("Firefighter", "s_m_y_fireman_01"),
			SKIN("Paramedic", "s_m_m_paramedic_01"), SKIN("Marine", "s_m_y_marine_01"), SKIN("Pilot", "s_m_m_pilot_01"),
			SKIN("Clown", "s_m_y_clown_01"), SKIN("Mime", "s_m_y_mime"), SKIN("Alien", "s_m_m_movalien_01"),
			SKIN("Astronaut", "s_m_m_movspace_01"), SKIN("Zombie", "u_m_y_zombie_01"), SKIN("Impotent Rage", "u_m_y_imporage"),
			SKIN("Space Ranger", "u_m_y_rsranger_01"), SKIN("Jesus", "u_m_m_jesus_01"), SKIN("Bigfoot", "ig_orleans"),
			SKIN("Hipster", "a_m_y_hipster_01"), SKIN("Beach", "a_f_y_beach_01"), SKIN("Bodybuilder", "a_m_y_musclbeac_01"),
		} },
		{ "Animals", "Animals can't use weapons or vehicles.", {
			SKIN("Chop", "a_c_chop"), SKIN("Husky", "a_c_husky"), SKIN("Retriever", "a_c_retriever"),
			SKIN("Rottweiler", "a_c_rottweiler"), SKIN("Shepherd", "a_c_shepherd"), SKIN("Cat", "a_c_cat_01"),
			SKIN("Cow", "a_c_cow"), SKIN("Pig", "a_c_pig"), SKIN("Boar", "a_c_boar"), SKIN("Deer", "a_c_deer"),
			SKIN("Coyote", "a_c_coyote"), SKIN("Mountain lion", "a_c_mtlion"), SKIN("Chimp", "a_c_chimp"),
			SKIN("Monkey", "a_c_rhesus"), SKIN("Chicken", "a_c_hen"), SKIN("Rabbit", "a_c_rabbit_01"),
		} },
	} },
	{ "Vehicle", {
		{ "Stays on", NULL, {
			TOGGLE("Invincible vehicle", "No damage, no wrecks", TR_VEH_INVINCIBLE),
			TOGGLE("Tyres can't burst", NULL, TR_VEH_TYRES),
			TOGGLE("Seat belt", "You stay in at a crash", TR_SEATBELT),
			TOGGLE("Engine power ×1.8", NULL, TR_VEH_POWER),
			TOGGLE("Stay outside new vehicles", "Spawned ones park in front of you", TR_SPAWN_OUTSIDE),
		} },
		{ "The one you're in", NULL, {
			COMMAND("Repair", NULL, "vehicle repair"),
			COMMAND("Wash", NULL, "vehicle clean"),
			COMMAND("Random paint", NULL, "vehicle paint"),
			COMMAND("Flip upright", NULL, "vehicle flip"),
			PAGE("Upgrades", "Each part one by one: engine, brakes, wheels, paint, body", PAGE_MODS, "wrench.and.screwdriver.fill"),	// 2026-10-29
			COMMAND("Performance upgrades", "Engine, brakes, gearbox, suspension, armour, turbo", "vehicle upgrade"),
		} },
	} },
	{ "Spawn a vehicle", {
		{ "Super", NULL, {
			SPAWN("Adder", "adder"), SPAWN("Entity XF", "entityxf"), SPAWN("Cheetah", "cheetah"), SPAWN("Infernus", "infernus"),
			SPAWN("Vacca", "vacca"), SPAWN("Bullet", "bullet"), SPAWN("Voltic", "voltic"),
		} },
		{ "Sports", NULL, {
			SPAWN("Banshee", "banshee"), SPAWN("Carbonizzare", "carbonizzare"), SPAWN("Comet", "comet2"), SPAWN("Coquette", "coquette"),
			SPAWN("Elegy RH8", "elegy2"), SPAWN("Feltzer", "feltzer2"), SPAWN("9F", "ninef"), SPAWN("Rapid GT", "rapidgt"),
			SPAWN("Sultan", "sultan"), SPAWN("Surano", "surano"), SPAWN("Schwartzer", "schwarzer"), SPAWN("Buffalo S", "buffalo2"),
		} },
		{ "Classics and muscle", NULL, {
			SPAWN("JB 700", "jb700"), SPAWN("Z-Type", "ztype"), SPAWN("Stinger GT", "stingergt"), SPAWN("Monroe", "monroe"),
			SPAWN("Manana", "manana"), SPAWN("Tornado", "tornado"), SPAWN("Dominator", "dominator"), SPAWN("Gauntlet", "gauntlet"),
			SPAWN("Sabre Turbo", "sabregt"), SPAWN("Vigero", "vigero"), SPAWN("Phoenix", "phoenix"), SPAWN("Dukes", "dukes"),
			SPAWN("Duke O'Death", "dukes2"),
		} },
		{ "Sedans, SUVs and off-road", NULL, {
			SPAWN("Tailgater", "tailgater"), SPAWN("Oracle", "oracle"), SPAWN("Felon", "felon"), SPAWN("Washington", "washington"),
			SPAWN("Stretch limo", "stretch"), SPAWN("Super Diamond", "superd"), SPAWN("Baller", "baller"), SPAWN("Granger", "granger"),
			SPAWN("Landstalker", "landstalker"), SPAWN("Mesa", "mesa"), SPAWN("Sandking", "sandking"), SPAWN("Rebel", "rebel"),
			SPAWN("Dune buggy", "dune"), SPAWN("Injection", "bfinjection"), SPAWN("Blazer ATV", "blazer"), SPAWN("Kalahari", "kalahari"),
		} },
		{ "Motorcycles and bicycles", NULL, {
			SPAWN("Bati 801", "bati"), SPAWN("Akuma", "akuma"), SPAWN("Double-T", "double"), SPAWN("PCJ-600", "pcj"),
			SPAWN("Ruffian", "ruffian"), SPAWN("Sanchez", "sanchez"), SPAWN("Vader", "vader"), SPAWN("Hexer", "hexer"),
			SPAWN("Daemon", "daemon"), SPAWN("Faggio", "faggio2"), SPAWN("Bagger", "bagger"), SPAWN("BMX", "bmx"),
			SPAWN("Scorcher", "scorcher"), SPAWN("Cruiser", "cruiser"),
		} },
		{ "Emergency and military", NULL, {
			SPAWN("Police cruiser", "police"), SPAWN("Police Buffalo", "police2"), SPAWN("Unmarked cruiser", "police4"), SPAWN("Sheriff", "sheriff"),
			SPAWN("FIB Buffalo", "fbi"), SPAWN("Police bike", "policeb"), SPAWN("Ambulance", "ambulance"), SPAWN("Fire truck", "firetruk"),
			SPAWN("Riot van", "riot"), SPAWN("Rhino tank", "rhino"), SPAWN("Barracks", "barracks"), SPAWN("Crusader", "crusader"),
		} },
		{ "Work and fun", NULL, {
			SPAWN("Bus", "bus"), SPAWN("Coach", "coach"), SPAWN("Trashmaster", "trash"), SPAWN("Flatbed", "flatbed"),
			SPAWN("Tow truck", "towtruck"), SPAWN("Forklift", "forklift"), SPAWN("Caddy", "caddy"), SPAWN("Bulldozer", "bulldozer"),
			SPAWN("Dump truck", "dump"), SPAWN("Airtug", "airtug"),
		} },
		{ "Helicopters", NULL, {
			SPAWN("Buzzard", "buzzard"), SPAWN("Maverick", "maverick"), SPAWN("Frogger", "frogger"), SPAWN("Police Maverick", "polmav"),
			SPAWN("Annihilator", "annihilator"), SPAWN("Cargobob", "cargobob"), SPAWN("Skylift", "skylift"),
		} },
		{ "Planes", "They start in the air. With Stay outside new vehicles on they park on the ground, for a runway take-off.", {
			SPAWN("P-996 Lazer", "lazer"), SPAWN("Mallard", "stunt"), SPAWN("Duster", "duster"), SPAWN("Cuban 800", "cuban800"),
			SPAWN("Mammatus", "mammatus"), SPAWN("Velum", "velum"), SPAWN("Luxor", "luxor"), SPAWN("Shamal", "shamal"),
			SPAWN("Titan", "titan"), SPAWN("Dodo", "dodo"),
		} },
		{ "Boats", "Spawn them by the water.", {
			SPAWN("Jetmax", "jetmax"), SPAWN("Squalo", "squalo"), SPAWN("Seashark", "seashark"), SPAWN("Speeder", "speeder"),
			SPAWN("Marquis", "marquis"), SPAWN("Tropic", "tropic"), SPAWN("Dinghy", "dinghy"), SPAWN("Police Predator", "predator"),
			SPAWN("Submersible", "submersible"), SPAWN("Kraken", "submersible2"),
		} },
	} },
	{ "Weapons", {
		{ NULL, "Weapons and their attachments stay with you when you change skins.", {
			COMMAND("All weapons", "Every weapon this game's data has, with ammo", "weapons"),
			COMMAND("All weapons with attachments", "Largest magazines, scopes, suppressors, flashlights, grips", "weapons full"),	// 2026-10-30
			PAGE("Attachments and tint", "The weapon in your hands, part by part", PAGE_ARMOURY, "wrench.adjustable.fill"),
		} },
		{ "Stays on", NULL, {
			TOGGLE("Infinite ammo", "No end to the reserve", TR_INFINITE_AMMO),
			TOGGLE("No reloading", "The clip never runs out", TR_NO_RELOAD),
			TOGGLE("Fire bullets", "Shots set people on fire", TR_FIRE_AMMO),	// batch 153: details
			TOGGLE("Explosive bullets", "Shots explode · in GTA Online only while you're alone in the session", TR_EXPLOSIVE_AMMO),
			TOGGLE("Explosive punches", "Punches explode · in GTA Online only while you're alone in the session", TR_EXPLOSIVE_MELEE),
		} },
	} },
	{ "World", {
		{ "Stays on", NULL, {
			TOGGLE("Moon gravity", NULL, TR_MOON_GRAVITY),
			TOGGLE("No police cars", "None drive around on their own", TR_NO_COPS),
			TOGGLE("Blackout", "City lights off", TR_BLACKOUT),
			TOGGLE("Slow motion", NULL, TR_SLOWMO),
			TOGGLE("Hide HUD", "Minimap and HUD off, for screenshots", TR_HIDE_HUD),
		} },
		{ "Do it now", NULL, {
			COMMAND("Clear the area", "Traffic and people within 100 m", "clear"),
			COMMAND("Next radio track", NULL, "radio next"),
		} },
	} },
	{ "Time", {
		{ "Do it now", NULL, {
			COMMAND("One hour later", NULL, "time +"), COMMAND("One hour earlier", NULL, "time -"),
			COMMAND("Morning (6:00)", NULL, "time 6"), COMMAND("Noon", NULL, "time 12"),
			COMMAND("Evening (18:00)", NULL, "time 18"), COMMAND("Midnight", NULL, "time 0"),
		} },
		{ "Stays on", NULL, {
			TOGGLE("Freeze time", NULL, TR_FREEZE_TIME),
			TOGGLE("Follow this device's clock", NULL, TR_SYNC_TIME),
		} },
	} },
	{ "Weather", {
		{ NULL, "Off: the weather changes on its own again from the one you pick.", {
			TOGGLE("Keep the weather", NULL, TR_KEEP_WEATHER),
		} },
		{ "Weather", NULL, {
			COMMAND("Extra sunny", NULL, "weather EXTRASUNNY"), COMMAND("Clear", NULL, "weather CLEAR"),
			COMMAND("Clouds", NULL, "weather CLOUDS"), COMMAND("Smog", NULL, "weather SMOG"),
			COMMAND("Foggy", NULL, "weather FOGGY"), COMMAND("Overcast", NULL, "weather OVERCAST"),
			COMMAND("Rain", NULL, "weather RAIN"), COMMAND("Thunder", NULL, "weather THUNDER"),
			COMMAND("Clearing", NULL, "weather CLEARING"), COMMAND("Neutral", NULL, "weather NEUTRAL"),
			COMMAND("Snow", NULL, "weather SNOW"), COMMAND("Blizzard", NULL, "weather BLIZZARD"),
			COMMAND("Light snow", NULL, "weather SNOWLIGHT"), COMMAND("Christmas", NULL, "weather XMAS"),
		} },
	} },
	{ "Cheat codes", {
		{ "Player", "Cheat codes work as typed into the PC's cheat console: some missions block them, and they keep achievements off for the session.", {
			CHEAT("Invincibility", "5 minutes", "PAINKILLER"), CHEAT("Max health and armor", NULL, "TURTLE"),
			CHEAT("Recharge special ability", NULL, "POWERUP"), CHEAT("Super jump", NULL, "HOPTOIT"),
			CHEAT("Fast run", NULL, "CATCHME"), CHEAT("Fast swim", NULL, "GOTGILLS"), CHEAT("Drunk mode", NULL, "LIQUOR"),
			CHEAT("Skyfall", NULL, "SKYFALL"), CHEAT("Parachute", NULL, "SKYDIVE"),
		} },
		{ "Weapons", NULL, {
			CHEAT("Weapons and ammo", NULL, "TOOLUP"), CHEAT("Explosive ammo", NULL, "HIGHEX"),
			CHEAT("Flaming bullets", NULL, "INCENDIARY"), CHEAT("Explosive melee", NULL, "HOTHANDS"),
			CHEAT("Slow-motion aim", NULL, "DEADEYE"),
		} },
		{ "World", NULL, {
			CHEAT("Lower wanted level", NULL, "LAWYERUP"), CHEAT("Raise wanted level", NULL, "FUGITIVE"),
			CHEAT("Change weather", NULL, "MAKEITRAIN"), CHEAT("Slow motion", NULL, "SLOWMO"),
			CHEAT("Moon gravity", NULL, "FLOATER"), CHEAT("Slidey cars", NULL, "SNOWDAY"),
		} },
		{ "Spawn a vehicle", "Duke O'Death, Kraken and Dodo need the game's returning-player bonus here: the trainer's spawner has them.", {
			CHEAT("Buzzard", "Attack helicopter", "BUZZOFF"), CHEAT("Comet", NULL, "COMET"), CHEAT("Rapid GT", NULL, "RAPIDGT"),
			CHEAT("PCJ-600", NULL, "ROCKET"), CHEAT("Sanchez", NULL, "OFFROAD"), CHEAT("BMX", NULL, "BANDIT"),
			CHEAT("Stretch limo", NULL, "VINEWOOD"), CHEAT("Trashmaster", NULL, "TRASHED"), CHEAT("Caddy", NULL, "HOLEIN1"),
			CHEAT("Stunt plane", NULL, "BARNSTORM"), CHEAT("Duster", NULL, "FLYSPRAY"), CHEAT("Duke O'Death", NULL, "DEATHCAR"),
			CHEAT("Kraken", "Submarine", "BUBBLES"), CHEAT("Dodo", "Seaplane", "EXTINCT"),
		} },
	} },
	{ "GTA Online", {} },	// PAGE_ONLINE: the rows are the session's (OnlineSections)
	{ "Upgrades", {} },		// PAGE_MODS: the vehicle's (ModsSections)
	{ "Jobs", {} },			// PAGE_JOBS: GTA Online's jobs (JobsSections)
	{ "Work", {} },			// PAGE_WORK: work in free roam (WorkSections, 2026-11-01)
	// 2026-11-07 (game batch 146, the user's list from a tester's ideas): companions and super powers
	{ "Bodyguards", {
		{ "Hire one", "They follow you, fight whoever fights you and get into your vehicle with you.", {
			COMMAND("Bodyguard", "Suit and pistol", "guard bodyguard"),
			COMMAND("SWAT", "Carbine rifle", "guard swat"),
			COMMAND("Marine", "Assault rifle", "guard marine"),
			COMMAND("Merryweather", "Advanced rifle", "guard merryweather"),
			COMMAND("FIB agent", "Carbine rifle", "guard fib"),
			COMMAND("Ballas", "Micro SMG", "guard ballas"),
			COMMAND("Families", "Pistol", "guard families"),
			COMMAND("Vagos", "SMG", "guard vagos"),
			COMMAND("Lost MC biker", "Sawn-off shotgun", "guard lost"),
			COMMAND("GTA Online character", "A random face, carbine rifle", "guard online_m"),	// 2026-11-13: a man (a woman's below)
			COMMAND("Chop", "A dog who bites", "guard chop"),
		} },
		// 2026-11-13 (game batch 153, a supporter's wishlist: "female NPCs in hire list")
		{ "Hire a woman", "The first one you hire sits beside you, the next ones in the back.", {
			COMMAND("Police officer", "Pistol", "guard cop_f"),
			COMMAND("Sheriff's deputy", "Pump shotgun", "guard sheriff_f"),
			COMMAND("Park ranger", "Carbine rifle", "guard ranger_f"),
			COMMAND("Ballas", "Micro SMG", "guard ballas_f"),
			COMMAND("Families", "Pistol", "guard families_f"),
			COMMAND("Vagos", "SMG", "guard vagos_f"),
			COMMAND("Lost MC biker", "Sawn-off shotgun", "guard lost_f"),
			COMMAND("GTA Online character", "A random face, carbine rifle", "guard online_f"),
		} },
		{ "What they do", NULL, {
			COMMAND("Follow me", "Stay close and fight", "guards follow"),
			COMMAND("Hold this position", "Stay where they are and guard it", "guards hold"),
			COMMAND("Attack", "Go after every enemy around", "guards attack"),
			// batch 157 (a tester: "Custom Gang ... behavior modes (Patrol / Follow Boss / Aggressive)", "recruiting NPCs")
			COMMAND("Patrol this area", "They walk about where you stand now, 25 m around", "guards patrol"),
			COMMAND("Recruit someone", "Aim at a person, or stand next to them: they join you", "guards recruit"),
			COMMAND("Dismiss all", "They walk off and are gone", "guards clear"),
#if TARGET_OS_IPHONE
			// 2026-11-13 (game batch 153, a supporter's wishlist: "touch command wheel Follow/Hold/Attack"): an app setting (touchpad.mm GuardButtons)
			{ "Buttons on Screen", "Follow, Hold and Attack as touch buttons while you play. Edit controls in the pause menu moves them.", ITEM_TOGGLE, "guardButtons", 0, 0, NULL },
#endif
		} },
		// batch 157 (the tester: "couple emotes (Hugging, Holding Hands, Dancing, Selfie Poses)"): GTA Online's own pairs
		{ "With them", "With the bodyguard nearest you, on foot. Their own page in Active squad picks one.", {
			COMMAND("Hug", NULL, "guards emote hug"), COMMAND("Kiss", NULL, "guards emote kiss"),
			COMMAND("Handshake", NULL, "guards emote handshake"), COMMAND("High five", NULL, "guards emote highfive"),
			COMMAND("Bro hug", NULL, "guards emote brohug"), COMMAND("Fist bump", NULL, "guards emote fistbump"),
			COMMAND("Backslap", NULL, "guards emote backslap"), COMMAND("Manly handshake", NULL, "guards emote manlyhandshake"),
			// batch 169 (a tester: "a Loop/Hold Pose toggle with a clean camera for screenshots", "hand-holding while walking",
			// "a gentle Bridal Carry for female bodyguards/partners")
			TOGGLE("Hold the pose", "For photos: the emote stops at its closest moment, with no HUD and the camera at the side. Done, or a step, lets go.", TR_EMOTE_HOLD),
			COMMAND("Hand in hand", "They walk beside you holding your hand. Again, running or aiming lets go.", "couple hands"),
			COMMAND("Carry in your arms", "Again puts them down", "couple carry arms"),
		} },
		{ "Their weapon", "For the ones you have and the next ones.", {
			COMMAND("Their own", "Each kind's, as listed above", "guards weapon default"),
			COMMAND("Pistol", NULL, "guards weapon WEAPON_PISTOL"), COMMAND("SMG", NULL, "guards weapon WEAPON_SMG"),
			COMMAND("Carbine rifle", NULL, "guards weapon WEAPON_CARBINERIFLE"), COMMAND("Pump shotgun", NULL, "guards weapon WEAPON_PUMPSHOTGUN"),
			COMMAND("Combat MG", NULL, "guards weapon WEAPON_COMBATMG"), COMMAND("Sniper rifle", NULL, "guards weapon WEAPON_SNIPERRIFLE"),
			COMMAND("RPG", NULL, "guards weapon WEAPON_RPG"), COMMAND("Knife", NULL, "guards weapon WEAPON_KNIFE"),
		} },
		{ "Stays on", NULL, {
			TOGGLE("Keep them on foot", "Off: they get into the vehicle you get into, as many as fit", TR_GUARDS_ON_FOOT),
			// batch 157 (the tester: "For 2-door sports cars with extra guards, spawn an escort vehicle to form a convoy")
			TOGGLE("Escort car", "Those who don't fit in your vehicle follow you in a car of their own", TR_GUARDS_CONVOY),
			TOGGLE("Invincible bodyguards", NULL, TR_GUARDS_GOD),
		} },
#if TARGET_OS_IPHONE
		{ "How many at once", "Up to 4 to start with: more people to think for costs a phone frame rate.", {
#else
		{ "How many at once", "Up to 8 to start with.", {
#endif
			COMMAND("Up to 2", NULL, "guards limit 2"), COMMAND("Up to 4", NULL, "guards limit 4"),
			COMMAND("Up to 6", NULL, "guards limit 6"), COMMAND("Up to 8", NULL, "guards limit 8"),
		} },
	} },
	{ "Super powers", {
		{ "Stays on", "Until you switch it off. They don't move other players or their vehicles in GTA Online.", {
			TOGGLE("Super jump", NULL, TR_SUPER_JUMP),
			TOGGLE("High-speed dash", "Sprint to fly along the ground", TR_DASH),
			TOGGLE("Super punch", "Punches and kicks send people and cars flying", TR_SUPER_PUNCH),
			TOGGLE("Explosive melee", "Every punch explodes", TR_EXPLOSIVE_MELEE),
			TOGGLE("Telekinesis", "Aim at a car, a person or a thing: it floats where you aim, and a shot throws it", TR_TELEKINESIS),
			// 2026-11-13 (game batch 153, a supporter's wishlist: "flight + aerial slam")
			TOGGLE("Flight", "Jump, then hold Sprint to fly where you look, Jump to climb · Attack up high dives into a slam", TR_FLIGHT),
			TOGGLE("Invincibility", "God mode · in GTA Online only while you're alone in the session", TR_GOD),
		} },
		// 2026-11-13 (game batch 153, a supporter's wishlist: "sliders for Shockwave & Telekinesis force")
		{ "Strength", "Shockwave, Toss, Telekinesis's throw, the super punch and Flight's slam. Normal again when the game starts.", {
			COMMAND("Gentle", NULL, "power strength 0.5"), COMMAND("Normal", NULL, "power strength 1"),
			COMMAND("Strong", NULL, "power strength 2"), COMMAND("Extreme", NULL, "power strength 3"),
		} },
		{ "Do it now", NULL, {
			COMMAND("Toss the nearest vehicle", "Into the air", "power toss"),
			COMMAND("Shockwave", "Everyone and everything near you flies away", "power shockwave"),
#if TARGET_OS_IPHONE
			// 2026-11-09 (a tester: "add a button to activate these abilities directly without having to go into the trainer menu every
			// time"): an app setting, not one of the game's switches (code: its key, touchpad.mm PowerButtons), so it stays for every game
			{ "Buttons on Screen", "Toss and Shockwave as touch buttons while you play. Edit controls in the pause menu moves them.", ITEM_TOGGLE, "powerButtons", 0, 0, NULL },
#endif
		} },
	} },
	// batch 157 (the user's list: "Interaction menu (sp + mp)"; a tester: "couple emotes ... paired with native GTA ped voice
	// lines"; "an inventory wheel (coffee, tablet, phone etc)"): game macport_interact.cpp. M, a controller's View held, or
	// the touch controls' Interaction button opens this page
	{ "Interaction", {
		{ "Actions", "GTA Online's. Standing still the whole body moves, walking only the upper body.", {
			COMMAND("Wave", NULL, "interact action wave"), COMMAND("Thumbs up", NULL, "interact action thumbs_up"),
			COMMAND("Salute", NULL, "interact action salute"), COMMAND("Slow clap", NULL, "interact action slow_clap"),
			COMMAND("Face palm", NULL, "interact action face_palm"), COMMAND("Jazz hands", NULL, "interact action jazz_hands"),
			COMMAND("Peace", NULL, "interact action peace"), COMMAND("Blow kiss", NULL, "interact action blow_kiss"),
			COMMAND("Finger kiss", NULL, "interact action finger_kiss"), COMMAND("Shush", NULL, "interact action shush"),
			COMMAND("Surrender", NULL, "interact action surrender"), COMMAND("Photography", NULL, "interact action photography"),
			COMMAND("Rock out", NULL, "interact action rock"), COMMAND("Air guitar", NULL, "interact action air_guitar"),
			COMMAND("Air synth", NULL, "interact action air_synth"), COMMAND("Air drums", NULL, "interact action air_drums"),
			COMMAND("DJ", NULL, "interact action dj"), COMMAND("Knuckle crunch", NULL, "interact action knuckle_crunch"),
			COMMAND("Chicken taunt", NULL, "interact action chicken_taunt"), COMMAND("Chin brush", NULL, "interact action chin_brush"),
			COMMAND("No way", NULL, "interact action no_way"), COMMAND("Oh snap", NULL, "interact action oh_snap"),
			COMMAND("Mind blown", NULL, "interact action mind_blown"), COMMAND("Cry baby", NULL, "interact action cry_baby"),
			COMMAND("You loco", NULL, "interact action you_loco"), COMMAND("Shadow boxing", NULL, "interact action shadow_boxing"),
			COMMAND("Karate chops", NULL, "interact action karate_chops"), COMMAND("Respect", NULL, "interact action respect"),
			COMMAND("Call me", NULL, "interact action call_me"), COMMAND("Bang bang", NULL, "interact action bang_bang"),
			COMMAND("Thumb on ears", NULL, "interact action thumb_on_ears"), COMMAND("Raining cash", NULL, "interact action raining_cash"),
			COMMAND("Smoke flick", NULL, "interact action smoke_flick"), COMMAND("The finger", NULL, "interact action finger"),
			COMMAND("Stop", "Ends an action or a dance", "interact stop"),
		} },
		{ "Dance", "Until Stop, or until you walk off.", {
			COMMAND("Michael's", NULL, "interact dance michael"), COMMAND("Tao's", NULL, "interact dance tao"),
			COMMAND("Mountain dancer", NULL, "interact dance mountain"), COMMAND("Private dance", NULL, "interact dance private"),
			COMMAND("Uncle Disco", NULL, "interact dance disco"), COMMAND("The Woogie", NULL, "interact dance woogie"),
			COMMAND("Salsa roll", NULL, "interact dance salsa"), COMMAND("Raise the roof", NULL, "interact dance roof"),
			COMMAND("Banging tunes", NULL, "interact dance tunes"), COMMAND("Heart pumping", NULL, "interact dance heart"),
			COMMAND("Stop", NULL, "interact stop"),
		} },
		{ "With a bodyguard", "The one nearest you, on foot (Bodyguards hires them). Each says something too.", {
			COMMAND("Hug", NULL, "guards emote hug"), COMMAND("Kiss", NULL, "guards emote kiss"),
			COMMAND("Handshake", NULL, "guards emote handshake"), COMMAND("High five", NULL, "guards emote highfive"),
			COMMAND("Bro hug", NULL, "guards emote brohug"), COMMAND("Fist bump", NULL, "guards emote fistbump"),
			COMMAND("Backslap", NULL, "guards emote backslap"), COMMAND("Dance together", "Michael's dance, face to face", "interact dancewith michael"),
			COMMAND("Selfie together", "You take it, they pose beside you", "interact selfie"),
			TOGGLE("Hold the pose", "For photos: stops at its closest moment, no HUD, the camera at the side", TR_EMOTE_HOLD),
			COMMAND("Hand in hand", "Again lets go", "couple hands"),
		} },
		// batch 169 (a tester: "GTA VI-Style Carry, Bridal Carry, Tie-Up & Trunk System", "Context-Sensitive Touch Prompts"): next to
		// someone knocked down, tied up, a bodyguard you face, or a car's trunk, the same choices come up as buttons by themselves
		{ "Carry and tie up", "Someone knocked down or tied up, or a bodyguard, right next to you. Standing there, the same choices come up as buttons (and as keys).", {
			COMMAND("Carry", "Over your shoulder; a woman bodyguard in your arms. Again puts them down.", "couple carry"),
			COMMAND("Carry over the shoulder", NULL, "couple carry shoulder"), COMMAND("Carry in your arms", NULL, "couple carry arms"),
			COMMAND("Put them in the car", "Carrying, by a car's side: the back seat first", "couple seat"),
			COMMAND("Put them in the trunk", "Carrying, at the back of a car", "couple trunk"),
			COMMAND("Take them out of the trunk", "At the back of the car", "couple untrunk"),
			COMMAND("Tie up / untie", "Hands behind the back: they don't run, fight or get out of a car", "couple tie"),
		} },
		{ "Inventory", "In your hands, as the game's people carry them. Put away in a vehicle, in water or when you draw a weapon.", {
			COMMAND("Coffee", NULL, "hold coffee"), COMMAND("Beer", NULL, "hold beer"), COMMAND("Bottle in a paper bag", NULL, "hold bottle"),
			COMMAND("Phone call", NULL, "hold phone"), COMMAND("Phone, texting", NULL, "hold texting"), COMMAND("Tablet", NULL, "hold tablet"),
			COMMAND("Clipboard", NULL, "hold clipboard"), COMMAND("Briefcase", NULL, "hold briefcase"), COMMAND("Cigarette", NULL, "hold cigarette"),
			COMMAND("Joint", NULL, "hold joint"), COMMAND("Donut", NULL, "hold donut"), COMMAND("Bagel", NULL, "hold bagel"),
			COMMAND("Sandwich", NULL, "hold sandwich"), COMMAND("Nothing", "Put it away", "hold none"),
		} },
		{ "Walk style", "Kept until you pick Normal, through a skin change too.", {
			COMMAND("Normal", NULL, "interact walk normal"), COMMAND("Gangster", NULL, "interact walk gangster"),
			COMMAND("Tough", NULL, "interact walk tough"), COMMAND("Posh", NULL, "interact walk posh"), COMMAND("Femme", NULL, "interact walk femme"),
			COMMAND("Sassy", NULL, "interact walk sassy"), COMMAND("Business", NULL, "interact walk business"), COMMAND("Sad", NULL, "interact walk sad"),
			COMMAND("Scared", NULL, "interact walk scared"), COMMAND("Injured", NULL, "interact walk injured"), COMMAND("Hipster", NULL, "interact walk hipster"),
			COMMAND("Hobo", NULL, "interact walk hobo"), COMMAND("Brave", NULL, "interact walk brave"), COMMAND("Confident", NULL, "interact walk confident"),
			COMMAND("Swagger", NULL, "interact walk swagger"), COMMAND("Money", NULL, "interact walk money"), COMMAND("Tipsy", NULL, "interact walk drunk"),
			COMMAND("Drunk", NULL, "interact walk verydrunk"), COMMAND("Sexy", NULL, "interact walk sexy"), COMMAND("Heels", NULL, "interact walk heels"),
			COMMAND("Arrogant", NULL, "interact walk arrogant"),
		} },
		{ "Mood", "Your face when you're not talking.", {
			COMMAND("Normal", NULL, "interact mood normal"), COMMAND("Happy", NULL, "interact mood happy"), COMMAND("Angry", NULL, "interact mood angry"),
			COMMAND("Smug", NULL, "interact mood smug"), COMMAND("Stressed", NULL, "interact mood stressed"), COMMAND("Sulky", NULL, "interact mood sulk"),
			COMMAND("Excited", NULL, "interact mood excited"), COMMAND("Frustrated", NULL, "interact mood frustrated"), COMMAND("Injured", NULL, "interact mood injured"),
			COMMAND("Aiming", NULL, "interact mood aiming"),
		} },
		{ "Vehicle", "The one you're in, or your last one within 25 m.", {
			COMMAND("Engine on / off", NULL, "interact vehicle engine"), COMMAND("Lock / unlock", NULL, "interact vehicle lock"),
			COMMAND("Doors open / shut", NULL, "interact vehicle doors"), COMMAND("Hood", NULL, "interact vehicle hood"),
			COMMAND("Trunk", NULL, "interact vehicle trunk"), COMMAND("Windows down", NULL, "interact vehicle windowsdown"),
			COMMAND("Windows up", NULL, "interact vehicle windowsup"),
		} },
		{ "Quick GPS", "A waypoint to the nearest one.", {
			COMMAND("Ammu-Nation", NULL, "interact gps ammunation"), COMMAND("Clothes store", NULL, "interact gps clothes"),
			COMMAND("Barber", NULL, "interact gps barber"), COMMAND("Tattoo parlor", NULL, "interact gps tattoo"),
			COMMAND("Los Santos Customs", NULL, "interact gps lscustoms"), COMMAND("Hospital", NULL, "interact gps hospital"),
			COMMAND("Police station", NULL, "interact gps police"), COMMAND("Airport", NULL, "interact gps airport"),
		} },
		{ "You", NULL, {
			COMMAND("Kill yourself", NULL, "interact suicide"),
		} },
	} },
};
static_assert(sizeof(kPages) / sizeof(kPages[0]) == PAGE_COUNT, "a page per PAGE_*");

// ---------------------------------------------------------------- what a page shows
// A row as the table shows it: a kPages item, or (2026-10-25) one of the game's vehicles on the spawner
@interface CMRow : NSObject
@property (nonatomic, copy) NSString *title, *detail, *code, *symbol, *find;	// find: what a search matches (nil: the title)
@property (nonatomic) ItemKind kind;
@property (nonatomic) unsigned long long bit;
@property (nonatomic) int page;
@end
@implementation CMRow
@end
@interface CMSection : NSObject
@property (nonatomic, copy) NSString *name, *footer;
@property (nonatomic, copy) NSArray<CMRow *> *rows;
@property (nonatomic) BOOL counted;	// the header says how many rows
- (NSString *)header;
@end
@implementation CMSection
- (NSString *)header { return self.counted ? [NSString stringWithFormat:@"%@ (%lu)", self.name, (unsigned long)self.rows.count] : self.name; }
@end

static CMRow *RowFrom(const Item &item)
{
	CMRow *r = [CMRow new];
	r.title = @(item.title);
	r.detail = item.detail ? @(item.detail) : (item.kind == ITEM_CHEAT ? @(item.code) : nil);
	r.code = item.code ? @(item.code) : nil;
	r.symbol = item.symbol ? @(item.symbol) : nil;
	r.kind = item.kind;
	r.bit = item.bit;
	r.page = item.page;
	return r;
}

static NSUInteger VehicleCount()
{
	os_unfair_lock_lock(&s_lock);
	NSUInteger n = 0;
	for (char c : s_vehicles) n += c == '\n';
	os_unfair_lock_unlock(&s_lock);
	return n;
}

// The GTA Online updates' packs as the mods release names them (make_mods_release.py ONLINE): the update's name, else nil
static NSString *OnlineUpdateName(NSString *pack)
{
	static NSDictionary<NSString *, NSString *> *s_names = @{
		@"mpchristmas2": @"Festive Surprise 2014", @"mpheist": @"Heists", @"mpluxe": @"Ill-Gotten Gains Part 1",
		@"mpluxe2": @"Ill-Gotten Gains Part 2", @"mpreplay": @"mpreplay", @"mplowrider": @"Lowriders", @"mphalloween": @"Halloween Surprise",
		@"mpapartment": @"Executives and Other Criminals", @"mpxmas_604490": @"Festive Surprise 2015", @"mpjanuary2016": @"January 2016 Update",
		@"mpvalentines2": @"Be My Valentine 2016", @"mplowrider2": @"Lowriders: Custom Classics",
		@"mpexecutive": @"Further Adventures in Finance and Felony", @"mpstunt": @"Cunning Stunts", @"mpbiker": @"Bikers",
		@"mpimportexport": @"Import/Export", @"mpspecialraces": @"Special Vehicle Circuit", @"mpgunrunning": @"Gunrunning",
		@"mpairraces": @"mpairraces", @"mpsmuggler": @"Smuggler's Run", @"mpchristmas2017": @"The Doomsday Heist",
		@"mpassault": @"Super Sport Series", @"mpbattle": @"After Hours", @"mpchristmas2018": @"Arena War",
		@"mpvinewood": @"The Diamond Casino & Resort", @"mpheist3": @"The Diamond Casino Heist", @"mpsum": @"Los Santos Summer Special",
		@"mpheist4": @"The Cayo Perico Heist", @"mptuner": @"Los Santos Tuners", @"mpsecurity": @"The Contract",
		@"mpsum2": @"The Criminal Enterprises",
	};
	return s_names[pack.lowercaseString];
}

// The game's vehicles by class (eVehicleClass), in the order of its own menus, each class's by name; nil until the game
// sent them (the spawner then shows kPages' list). Add-on packs' cars (mods folder) come first, in a section of their own;
// the GTA Online updates' packs' cars (batch 105: hundreds with all of them on) are in their classes, the update named.
static NSArray<CMSection *> *VehicleSections()
{
	os_unfair_lock_lock(&s_lock);
	NSString *list = s_vehicles.empty() ? nil : @(s_vehicles.c_str());
	os_unfair_lock_unlock(&s_lock);
	if (!list) return nil;
	static const struct { int cls; const char *name; const char *footer; } kOrder[] = {
		{ 7, "Super", NULL }, { 6, "Sports", NULL }, { 5, "Sports Classics", NULL }, { 4, "Muscle", NULL }, { 3, "Coupes", NULL },
		{ 1, "Sedans", NULL }, { 0, "Compacts", NULL }, { 2, "SUVs", NULL }, { 9, "Off-Road", NULL }, { 22, "Open Wheel", NULL },
		{ 8, "Motorcycles", NULL }, { 13, "Cycles", NULL }, { 18, "Emergency", NULL }, { 19, "Military", NULL }, { 17, "Service", NULL },
		{ 20, "Commercial", NULL }, { 10, "Industrial", NULL }, { 11, "Utility", NULL }, { 12, "Vans", NULL }, { 15, "Helicopters", NULL },
		{ 16, "Planes", "Planes and blimps start in the air. With Stay outside new vehicles on they park on the ground, for a runway take-off." },
		{ 14, "Boats", "Spawn them by the water." },
	};
	NSMutableDictionary<NSNumber *, NSMutableArray<CMRow *> *> *byClass = [NSMutableDictionary dictionary];
	for (NSString *line in [list componentsSeparatedByString:@"\n"])
	{
		NSArray<NSString *> *f = [line componentsSeparatedByString:@"\t"];
		if (f.count < 4 || !f[0].length) continue;
		NSString *model = f[0].lowercaseString;	// vehicles.meta writes some in capitals
		CMRow *r = [CMRow new];
		r.title = f[1].length ? f[1] : model.capitalizedString;	// no name in the game's text: the model's
		r.detail = f[2].length ? [NSString stringWithFormat:@"%@ · %@", f[2], model] : model;
		r.code = [@"spawn " stringByAppendingString:model];
		r.kind = ITEM_COMMAND;
		r.find = [NSString stringWithFormat:@"%@ %@ %@", r.title, f[2], model];
		NSNumber *cls = @(f[3].intValue);
		if (f.count >= 5 && f[4].length)	// from an add-on pack: listed with the pack, not in its class
		{
			NSString *update = OnlineUpdateName(f[4]);
			if (!update) cls = @(-1);
			NSString *from = update ?: f[4];
			r.detail = f[2].length ? [NSString stringWithFormat:@"%@ · %@ · %@", f[2], model, from] : [NSString stringWithFormat:@"%@ · %@", model, from];
			r.find = [r.find stringByAppendingFormat:@" %@ %@", f[4], update ? [update stringByAppendingString:@" online dlc"] : @"add-on"];
		}
		if (!byClass[cls]) byClass[cls] = [NSMutableArray array];
		[byClass[cls] addObject:r];
	}
	NSMutableArray<CMSection *> *out = [NSMutableArray array];
	NSMutableSet<NSNumber *> *done = [NSMutableSet set];
	void (^add)(NSNumber *, NSString *, NSString *) = ^(NSNumber *cls, NSString *name, NSString *footer) {
		NSArray<CMRow *> *rows = byClass[cls];
		if (!rows.count || [done containsObject:cls]) return;
		CMSection *s = [CMSection new];
		s.name = name;
		s.footer = footer;
		s.counted = YES;
		s.rows = [rows sortedArrayUsingComparator:^NSComparisonResult(CMRow *a, CMRow *b) {
			const NSComparisonResult c = [a.title localizedCaseInsensitiveCompare:b.title];
			return c != NSOrderedSame ? c : [a.detail compare:b.detail];
		}];
		[out addObject:s];
		[done addObject:cls];
	};
	add(@(-1), @"Add-on cars", @"From the mods folder (the launcher's MODS tab).");
	for (const auto &o : kOrder) add(@(o.cls), @(o.name), o.footer ? @(o.footer) : nil);
	for (NSNumber *cls in [byClass.allKeys sortedArrayUsingSelector:@selector(compare:)])	// a class newer than the table
		add(cls, @"Other", nil);
	return out.count ? out : nil;
}

// The interiors the teleports list (game batch 85), by the model of the game's interior: the story's places and the
// town's by name, a chain's branches by the shop's (the zone tells them apart). Left out (the user: "a car park teleport
// is not needed as well as the subway and stuff"): subway, road and rail tunnels, car parks, garages, guard towers, the
// cutscene sets, North Yankton's bank (its map isn't there), the replay editor's room, the airport's jet bridge (a
// corridor out on the apron), and the variants that would sit over a place's other state (Vangelico after the heist came
// out half built). A model not named here goes under Other.
enum { IN_STORY, IN_CLUBS, IN_SHOPS, IN_TOWN, IN_APARTMENTS, IN_OTHER, IN_SECTIONS };
static const char *const kInteriorSections[IN_SECTIONS] = { "Story places", "Clubs and bars", "Shops and services", "Around town",
                                                            "Online apartments", "Other" };
struct InteriorName { const char *model, *name; int section; };
static const InteriorName kInteriorNames[] = {
	{ "v_michael", "Michael's house", IN_STORY }, { "v_franklins", "Franklin's aunt's house", IN_STORY },
	{ "v_franklinshouse", "Franklin's house", IN_STORY }, { "v_trailer", "Trevor's trailer", IN_STORY },
	{ "v_trevors", "Floyd's apartment", IN_STORY }, { "v_lesters", "Lester's house", IN_STORY },
	{ "v_methlab", "Trevor's meth lab", IN_STORY }, { "v_ranch", "Martin Madrazo's ranch", IN_STORY },
	{ "v_58_sol_office", "Solomon Richards' office", IN_STORY }, { "v_psycheoffice", "Dr. Friedlander's office", IN_STORY },
	{ "v_faceoffice", "Lifeinvader", IN_STORY }, { "v_epsilonism", "Epsilon Program", IN_STORY },
	{ "v_office_lobby", "FIB building, lobby", IN_STORY }, { "v_fib01", "FIB building, offices 1", IN_STORY },
	{ "v_fib02", "FIB building, offices 2", IN_STORY }, { "v_fib03", "FIB building, offices 3", IN_STORY },
	{ "v_fib04", "FIB building, stairwell", IN_STORY }, { "v_cia", "IAA office", IN_STORY }, { "v_lab", "Humane Labs", IN_STORY },
	{ "v_bank", "Pacific Standard Bank", IN_STORY }, { "v_bank4", "Blaine County Savings Bank", IN_STORY },
	{ "v_finalebank", "Union Depository", IN_STORY }, { "v_coroner", "Morgue", IN_STORY },
	{ "v_farmhouse", "O'Neil farmhouse", IN_STORY }, { "v_factory1", "Cluckin' Bell factory 1", IN_STORY },
	{ "v_factory2", "Cluckin' Bell factory 2", IN_STORY }, { "v_factory3", "Cluckin' Bell factory 3", IN_STORY },
	{ "v_factory4", "Cluckin' Bell factory 4", IN_STORY }, { "v_sweat", "Sweatshop", IN_STORY },
	{ "v_torture", "Torture room", IN_STORY }, { "v_janitor", "Janitor's apartment", IN_STORY }, { "v_lockup", "Lock-up", IN_STORY },
	{ "v_chopshop", "Chop shop", IN_STORY },
	{ "v_strip3", "Vanilla Unicorn", IN_CLUBS }, { "v_bahama", "Bahama Mamas", IN_CLUBS }, { "v_rockclub", "Tequi-la-la", IN_CLUBS },
	{ "v_comedy", "Split Sides West", IN_CLUBS }, { "v_hicksbar", "Yellow Jack Inn", IN_CLUBS }, { "v_cinema", "Cinema", IN_CLUBS },
	{ "v_stadium", "Maze Bank Arena", IN_CLUBS },
	{ "v_shop_247", "24/7", IN_SHOPS }, { "v_gen_liquor", "Rob's Liquor", IN_SHOPS }, { "v_gasstation", "LTD Gasoline", IN_SHOPS },
	{ "v_gun2", "Ammu-Nation", IN_SHOPS }, { "v_gun", "Ammu-Nation with a range", IN_SHOPS },
	{ "v_clotheslo", "Discount Store", IN_SHOPS }, { "v_clothesmid", "Suburban", IN_SHOPS }, { "v_clotheshi", "Ponsonbys", IN_SHOPS },
	{ "v_barbers", "Barber", IN_SHOPS }, { "v_hairdresser", "Bob Mulét", IN_SHOPS }, { "v_tattoo", "Tattoo parlor", IN_SHOPS },
	{ "v_tattoo2", "Tattoo parlor", IN_SHOPS }, { "v_genbank", "Fleeca Bank", IN_SHOPS }, { "v_carmod", "Los Santos Customs", IN_SHOPS },
	{ "v_carmod3", "Los Santos Customs", IN_SHOPS }, { "v_carshowroom", "Premium Deluxe Motorsport", IN_SHOPS },
	{ "v_policehub", "Mission Row police station", IN_TOWN }, { "v_sheriff", "Sandy Shores Sheriff's office", IN_TOWN },
	{ "v_sheriff2", "Paleto Bay Sheriff's office", IN_TOWN }, { "v_firedept", "Fire station", IN_TOWN }, { "v_hospital", "Hospital", IN_TOWN },
	{ "v_hanger", "Airport hangar", IN_TOWN },
	{ "v_tower", "Fort Zancudo control tower", IN_TOWN }, { "v_dockcontrol", "Docks control room", IN_TOWN },
	{ "v_foundry", "Foundry", IN_TOWN }, { "v_abattoir", "Slaughterhouse", IN_TOWN }, { "v_recycle", "Recycling plant", IN_TOWN },
	{ "ch3_08_dam_corr_milo", "Land Act Dam corridor", IN_TOWN }, { "cs6_08_mine_int", "Mine", IN_TOWN },
	{ "ch3_01_trlr_int", "Wind farm trailer", IN_TOWN }, { "po1_08_warehouseint1", "Warehouse", IN_TOWN },
	{ "po1_08_warehouseint2", "Warehouse", IN_TOWN },
	{ "v_apartment_high", "High-end apartment", IN_APARTMENTS }, { "v_apart_midspaz", "Mid-range apartment", IN_APARTMENTS },
	{ "v_studio_lo", "Low-end apartment", IN_APARTMENTS }, { "v_motel_mp", "Motel room", IN_APARTMENTS },
};
static bool InteriorLeftOut(NSString *model, NSString *map)
{
	static NSSet<NSString *> *const kExact = [NSSet setWithArray:@[@"v_guardtower", @"milo_replay", @"v_cashdepot", @"v_refit", @"v_jewel2",
		@"v_trailertidy", @"v_trailertrash", @"v_sweatempty", @"v_garagel", @"v_garagem", @"v_garagem_sp", @"v_garages", @"vb_33_garage",
		@"v_michael_garage", @"v_mugshot", @"v_winningroom", @"v_ap1_01_d_int"]];
	if ([kExact containsObject:model] || [model hasPrefix:@"metro"]) return true;
	for (NSString *part in @[@"_subway", @"carpark", @"tun", @"railway", @"undpass", @"roadsb"])
		if ([model containsString:part]) return true;
	return [model isEqualToString:@"v_comedy"] && [map hasPrefix:@"hw1_blimp"];	// the online sets' copy of the club
}
static NSUInteger InteriorCount()
{
	os_unfair_lock_lock(&s_lock);
	NSString *list = s_interiors.empty() ? nil : @(s_interiors.c_str());
	os_unfair_lock_unlock(&s_lock);
	NSUInteger n = 0;
	for (NSString *line in [list componentsSeparatedByString:@"\n"])
	{
		NSArray<NSString *> *f = [line componentsSeparatedByString:@"\t"];
		n += f.count >= 5 && (f.count >= 7 || !InteriorLeftOut(f[1].lowercaseString, f[4].lowercaseString));	// 7 fields: the GTA Online interiors pack's
	}
	return n;
}
static NSArray<CMSection *> *InteriorSections()
{
	os_unfair_lock_lock(&s_lock);
	NSString *list = s_interiors.empty() ? nil : @(s_interiors.c_str());
	os_unfair_lock_unlock(&s_lock);
	if (!list) return nil;
	NSMutableDictionary<NSString *, NSValue *> *names = [NSMutableDictionary dictionary];
	for (NSUInteger i = 0; i < sizeof(kInteriorNames) / sizeof(kInteriorNames[0]); i++)
		names[@(kInteriorNames[i].model)] = [NSValue valueWithPointer:&kInteriorNames[i]];
	NSMutableArray<NSMutableArray<CMRow *> *> *bySection = [NSMutableArray array];
	for (int s = 0; s < IN_SECTIONS; s++) [bySection addObject:[NSMutableArray array]];
	NSMutableDictionary<NSString *, NSMutableArray<CMRow *> *> *packSections = [NSMutableDictionary dictionary];	// game batch 151
	for (NSString *line in [list componentsSeparatedByString:@"\n"])
	{
		NSArray<NSString *> *f = [line componentsSeparatedByString:@"\t"];
		if (f.count < 5 || !f[1].length) continue;
		NSString *model = f[1].lowercaseString, *zone = f[2];
		const BOOL fromPack = f.count >= 7 && f[5].length && f[6].length;	// game batch 151: its title and section
		if (!fromPack && InteriorLeftOut(model, f[4].lowercaseString)) continue;
		const InteriorName *known = (const InteriorName *)names[model].pointerValue;
		CMRow *r = [CMRow new];
		r.title = fromPack ? f[5] : known ? @(known->name) : [[model stringByReplacingOccurrencesOfString:@"_" withString:@" "] capitalizedString];
		r.detail = zone.length ? zone : nil;
		r.code = [@"interior " stringByAppendingString:f[0]];
		r.kind = ITEM_COMMAND;
		r.find = [NSString stringWithFormat:@"%@ %@ %@", r.title, zone, model];
		if (fromPack)
		{
			r.detail = nil;	// the pack's places are underground or out at sea: the zone says nothing
			NSMutableArray<CMRow *> *list = packSections[f[6]];
			if (!list) list = packSections[f[6]] = [NSMutableArray array];
			[list addObject:r];
			continue;
		}
		[bySection[known ? known->section : IN_OTHER] addObject:r];
	}
	NSComparator byTitle = ^NSComparisonResult(CMRow *a, CMRow *b) {
		const NSComparisonResult c = [a.title localizedCaseInsensitiveCompare:b.title];
		return c != NSOrderedSame ? c : [a.detail ?: @"" localizedCaseInsensitiveCompare:b.detail ?: @""];
	};
	NSMutableArray<CMSection *> *out = [NSMutableArray array];
	for (NSString *name in [packSections.allKeys sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)])	// the pack's first: what the player installed it for
	{
		if (Gta6Playing()) break;
		CMSection *sec = [CMSection new];
		sec.name = name;
		sec.counted = YES;
		sec.rows = [packSections[name] sortedArrayUsingComparator:byTitle];
		[out addObject:sec];
	}
	for (int s = 0; s < IN_SECTIONS; s++)
	{
		NSArray<CMRow *> *rows = [bySection[s] sortedArrayUsingComparator:byTitle];
		if (!rows.count) continue;
		if (s == IN_APARTMENTS && Gta6Playing()) continue;	// 2026-11-08: GTA Online's, not in GTA VI's trainer
		// the same place in the same zone more than once (apartments in one tower block, a chain twice in a
		// district): numbered
		NSCountedSet<NSString *> *seen = [NSCountedSet set];
		for (CMRow *r in rows) [seen addObject:[NSString stringWithFormat:@"%@\t%@", r.title, r.detail ?: @""]];
		NSMutableDictionary<NSString *, NSNumber *> *nth = [NSMutableDictionary dictionary];
		for (CMRow *r in rows)
		{
			NSString *key = [NSString stringWithFormat:@"%@\t%@", r.title, r.detail ?: @""];
			if ([seen countForObject:key] < 2) continue;
			nth[key] = @(nth[key].integerValue + 1);
			r.detail = r.detail.length ? [NSString stringWithFormat:@"%@ %ld", r.detail, (long)nth[key].integerValue]
			                           : [NSString stringWithFormat:@"%ld", (long)nth[key].integerValue];
		}
		CMSection *sec = [CMSection new];
		sec.name = @(kInteriorSections[s]);
		sec.counted = YES;
		sec.rows = rows;
		if (s == IN_STORY) sec.footer = @"Places story mode keeps shut are opened for you. You arrive on foot.";
		[out addObject:sec];
	}
	return out.count ? out : nil;
}

// batch 157 (a tester: "Official DLC peds (mpsecurity, mpheist4) are mixed with custom skin mods ... Split both menus into
// [Official DLCs], [Custom Mods] and [Favorites]"): Rockstar's own packs (the GTA Online updates the mods release names,
// their story and title updates) against everything else in the mods folder
static bool OfficialPack(NSString *pack)
{
	NSString *p = pack.lowercaseString;
	if (OnlineUpdateName(p)) return true;
	static NSSet<NSString *> *s_more = [NSSet setWithArray:@[@"mpbeach", @"mpbusiness", @"mpbusiness2", @"mphipster", @"mpindependence",
		@"mppilot", @"mplts", @"mpvalentines", @"mpchristmas", @"mpchristmas3", @"mpg9ec", @"mpsum2_g9ec", @"mpchristmas3_g9ec",
		@"mpheist_g9ec", @"spupgrade", @"mpxmas_604490"]];
	return [s_more containsObject:p] || [p hasPrefix:@"patchday"] || [p hasPrefix:@"mp2023_"] || [p hasPrefix:@"mp2024_"] ||
	       [p hasPrefix:@"mp2025_"] || [p hasPrefix:@"mp2026_"];
}
// The mods folder's characters (game batch 95): a section before the game's own skins, nil without any
static CMSection *AddonPedSection()
{
	os_unfair_lock_lock(&s_lock);
	NSString *list = s_peds.empty() ? nil : @(s_peds.c_str());
	os_unfair_lock_unlock(&s_lock);
	NSMutableArray<CMRow *> *rows = [NSMutableArray array];
	for (NSString *line in [list componentsSeparatedByString:@"\n"])
	{
		NSArray<NSString *> *f = [line componentsSeparatedByString:@"\t"];
		if (f.count < 2 || !f[0].length || !f[1].length) continue;	// (game batch 120: the game's own have no pack)
		CMRow *r = [CMRow new];
		r.title = f[0].lowercaseString;
		r.detail = f[1];
		r.code = [@"skin " stringByAppendingString:f[0].lowercaseString];
		r.kind = ITEM_COMMAND;
		r.find = [NSString stringWithFormat:@"%@ %@ add-on %@", f[0], f[1], OfficialPack(f[1]) ? @"dlc official rockstar" : @"mod custom"];
		[rows addObject:r];
	}
	if (!rows.count) return nil;
	CMSection *s = [CMSection new];
	s.name = @"Add-on characters";
	s.footer = @"From the mods folder (the launcher's MODS tab).";
	s.counted = YES;
	s.rows = [rows sortedArrayUsingComparator:^NSComparisonResult(CMRow *a, CMRow *b) { return [a.title localizedCaseInsensitiveCompare:b.title]; }];
	return s;
}
// batch 157: the same split in two, Rockstar's DLC packs (their update's name as the detail) and the player's own mods;
// either left out when empty
static NSArray<CMSection *> *SplitAddons(CMSection *all, NSString *dlcName, NSString *dlcFooter, NSString *modName, NSString *modFooter)
{
	if (!all) return @[];
	NSMutableArray<CMRow *> *dlc = [NSMutableArray array], *mods = [NSMutableArray array];
	for (CMRow *r in all.rows)
	{
		if (OfficialPack(r.detail ?: @""))
		{
			if (NSString *update = OnlineUpdateName(r.detail)) r.detail = [NSString stringWithFormat:@"%@ · %@", r.detail, update];
			[dlc addObject:r];
		}
		else [mods addObject:r];
	}
	NSMutableArray<CMSection *> *out = [NSMutableArray array];
	if (dlc.count)
	{
		CMSection *s = [CMSection new];
		s.name = dlcName;
		s.footer = dlcFooter;
		s.counted = YES;
		s.rows = dlc;
		[out addObject:s];
	}
	if (mods.count)
	{
		CMSection *s = [CMSection new];
		s.name = modName;
		s.footer = modFooter;
		s.counted = YES;
		s.rows = mods;
		[out addObject:s];
	}
	return out;
}
static NSArray<CMSection *> *AddonPedSections()
{
	return SplitAddons(AddonPedSection(), @"GTA Online DLC characters", @"Rockstar's GTA Online packs in the mods folder.",
	                   @"Your mods' characters", @"Add-on characters from your own mods (the launcher's MODS tab).");
}

// 2026-11-02 (game batch 120; the user: the trainer should let them "change to any skin beyond the few listed"): every
// character the game has (its list has the game's own with no pack since batch 120), grouped by the model's prefix
static NSArray<CMSection *> *AllPedSections()
{
	os_unfair_lock_lock(&s_lock);
	NSString *list = s_peds.empty() ? nil : @(s_peds.c_str());
	os_unfair_lock_unlock(&s_lock);
	static const struct { const char *prefix, *name; } kGroups[] = {
		{ "a_c_", "Animals" }, { "a_m_", "Men" }, { "a_f_", "Women" }, { "g_", "Gangs" }, { "s_", "Jobs and services" },
		{ "ig_", "Story characters" }, { "cs_", "Cutscene characters" }, { "csb_", "Cutscene characters" }, { "player_", "Story characters" },
		{ "u_", "Unique" }, { "mp_", "GTA Online" }, { "hc_", "GTA Online" },
	};
	NSMutableDictionary<NSString *, NSMutableArray<CMRow *> *> *byGroup = [NSMutableDictionary dictionary];
	NSMutableArray<NSString *> *order = [NSMutableArray array];
	for (const auto &g : kGroups)
		if (![order containsObject:@(g.name)]) [order addObject:@(g.name)];
	[order addObject:@"Other characters"];
	for (NSString *line in [list componentsSeparatedByString:@"\n"])
	{
		NSArray<NSString *> *f = [line componentsSeparatedByString:@"\t"];
		if (f.count < 2 || !f[0].length || f[1].length) continue;	// the game's own (add-ons: AddonPedSection)
		NSString *model = f[0].lowercaseString;
		NSString *group = @"Other characters";
		for (const auto &g : kGroups)
			if ([model hasPrefix:@(g.prefix)]) { group = @(g.name); break; }
		CMRow *r = [CMRow new];
		r.title = model;
		r.code = [@"skin " stringByAppendingString:model];
		r.kind = ITEM_COMMAND;
		if (!byGroup[group]) byGroup[group] = [NSMutableArray array];
		[byGroup[group] addObject:r];
	}
	NSMutableArray<CMSection *> *out = [NSMutableArray array];
	for (NSString *group in order)
	{
		if (!byGroup[group].count) continue;
		if (Gta6Playing() && [group isEqualToString:@"GTA Online"]) continue;	// 2026-11-08
		CMSection *s = [CMSection new];
		s.name = group;
		s.counted = YES;
		s.rows = [byGroup[group] sortedArrayUsingComparator:^NSComparisonResult(CMRow *a, CMRow *b) { return [a.title compare:b.title]; }];
		[out addObject:s];
	}
	if (out.count) out.firstObject.footer = nil;
	return out;
}

// A page's sections: kPages' (the root's spawner row with the count), the spawner's from the game when it sent them, the
// teleports' with the game's interiors after them, the skins' with the mods folder's characters before them
// ---------------------------------------------------------------- GTA Online (2026-10-29, game batch 99)
// The sandbox's session as the game reports it (online.mm): open one, the invite, players (the host can kick), the
// character. Rows with a "ui:" code are this panel's own (the clipboard, the share sheet); "online ..." go to the game.
// Batch 103: players on other networks join with the host's session code (p2p.cpp); the page shows the code, how each
// player is reached (directly or through the host) and how this device reaches the internet.
#include "online.h"
// 2026-11-05 (game batch 136, the user: "God mode in online only when solo on the server"): someone else in the session
static bool OthersInSession()
{
	std::vector<OnlinePlayer> players;
	if (!online_session_parse(NULL, NULL, &players)) return false;
	for (const OnlinePlayer &p : players) if (!p.local) return true;
	return false;
}
#include "p2p.h"
#include "heists.h"	// 2026-10-31 (game batch 107)
#include "voice_audio.h"	// 2026-11-02 (game batch 120): the microphone's mode
std::string online_job_status();	// jobs.mm (2026-10-31, game batch 108: the GTA Online page's cancel)
extern "C" int compat_OnlineMode(void);
// 2026-11-07: a player's row title (the name is whole characters since online_session_parse cleans it; never nil or empty)
static NSString *OnlinePlayerTitle(const OnlinePlayer &p)
{
	NSString *name = p.name.empty() ? nil : [NSString stringWithUTF8String:p.name.c_str()];
	return name.length ? name : @"A player";
}

static CMRow *OnlineRow(NSString *title, NSString *detail, NSString *code, NSString *symbol)
{
	CMRow *r = [CMRow new];
	r.title = title;
	r.detail = detail;
	r.code = code;
	r.symbol = symbol;
	r.kind = ITEM_COMMAND;
	return r;
}
static CMSection *OnlineSection(NSString *name, NSString *footer, NSArray<CMRow *> *rows)
{
	CMSection *s = [CMSection new];
	s.name = name;
	s.footer = footer;
	s.rows = rows;
	return s;
}
// 2026-11-01 (the user's list: "password for server sessions"): the password of this player's sessions (online.mm); set
// here or in the launcher's Settings › GTA Online, it counts for the joins from then on
static CMRow *OnlinePasswordRow()
{
	const bool on = !online_password().empty();
	return OnlineRow(on ? @"Session password: on" : @"Session password: none",
	                 on ? @"Players type it to join your sessions · tap to change or remove it" : @"Anyone with your code can join · tap to set one",
	                 @"ui:password", on ? @"lock.fill" : @"lock.open");
}
// ---------------------------------------------------------------- Work (2026-11-01, game batch 115: macport_work.cpp)
// The user's list: "roleplay factions based on the locations and deal with npcs in freemode". A job is picked here
// ("online work <id>"): the game puts its place on the map, the shift starts there, rounds pay into the sandbox's
// money; 5 rounds a rank (+5% pay each, compat online.mm's work.json). Game batch 119 (2026-11-02): the shift starts
// inside the place, in the job's uniform; loads carried by hand, deer skinned, suspects cuffed (the descriptions below).
struct WorkEntry { const char *id, *name, *about, *group, *symbol; };
static const WorkEntry kWork[] = {
	{ "cop_ls", "Police officer, Los Santos", "Mission Row: chase suspects, cuff them, book them at the station", "Law", "shield.fill" },
	{ "cop_sandy", "Sheriff's deputy, Sandy Shores", "The sheriff's office: arrests around Sandy Shores", "Law", "shield.fill" },
	{ "cop_paleto", "Sheriff's deputy, Paleto Bay", "The sheriff's office: arrests around Paleto Bay", "Law", "shield.fill" },
	{ "bounty", "Merryweather bounty hunter", "The docks: take out a target and his guards", "Law", "scope" },
	{ "bar_tequilala", "Bar restock, Tequi-la-la", "Load crates at a warehouse's yard, carry them into the bar", "Deliveries", "shippingbox.fill" },
	{ "vip_bahama", "VIP transfer, Bahama Mamas", "Pick up VIPs in the limo, bring them to the club", "Deliveries", "star.fill" },
	{ "atm", "ATM refill, Pacific Standard", "Carry the cash case from the armored van to cash machines", "Deliveries", "banknote.fill" },
	{ "meat", "Meat packer, Cluckin' Bell", "Load boxes at the Paleto factory, carry them to warehouses", "Deliveries", "shippingbox.fill" },
	{ "taxi", "Taxi driver", "Downtown Cab Co.: fares paid by the distance", "Deliveries", "car.fill" },
	{ "trash", "Trash collector", "The recycling plant: empty dumpsters into the truck", "Deliveries", "trash.fill" },
	{ "medic", "Paramedic", "The hospital: kneel by the injured, drive them in", "Care", "cross.case.fill" },
	{ "morgue", "Coroner", "The morgue: drag the bodies to the van", "Care", "cross.case.fill" },
	{ "errand_kidnap", "Errand boy: pick up a mark", "The torture room: grab the mark at gunpoint", "Hustle", "person.fill.questionmark" },
	{ "errand_rob", "Errand boy: hold-ups", "Aim at the mark until they hand over the cash", "Hustle", "hand.raised.fill" },
	{ "meth", "Meth cook, Sandy Shores", "Cook a batch in the lab, hand it to a buyer", "Hustle", "flame.fill" },
	{ "repo", "Repossessions for Simeon", "Take back exotic cars, bring them to the showroom", "Hustle", "key.fill" },
	{ "hunter", "Animal hunter", "The Great Chaparral hills: shoot deer, skin them where they lie", "Outdoors", "leaf.fill" },
	{ "social", "Social media manager, Lifeinvader", "Film content around town, post it from the office", "Office", "camera.fill" },
};
static NSString *WorkTitle(const std::string &id)
{
	for (const WorkEntry &w : kWork)
		if (id == w.id) return @(w.name);
	return @(id.c_str());
}
static NSArray<CMSection *> *WorkSections()
{
	NSMutableArray<CMSection *> *out = [NSMutableArray array];
	const std::string status = online_work_status();	// "<job>|on|<rounds>|<earned>"
	if (!status.empty())
	{
		NSArray<NSString *> *f = [@(status.c_str()) componentsSeparatedByString:@"|"];
		const bool on = f.count > 1 && [f[1] isEqualToString:@"on"];
		NSString *detail = !on ? @"On the way: go into its place to clock in" :
			[NSString stringWithFormat:@"On shift · %@ round%@ · $%@", f.count > 2 ? f[2] : @"0", f.count > 2 && [f[2] isEqualToString:@"1"] ? @"" : @"s", f.count > 3 ? f[3] : @"0"];
		[out addObject:OnlineSection(@"Now", @"Rounds pay as they're done; the vehicle stays where you leave it.",
		                             @[OnlineRow(WorkTitle(status.substr(0, status.find('|'))), detail, nil, @"briefcase.fill"),
		                               OnlineRow(@"Clock out", @"Back to free roam", @"online work quit", @"rectangle.portrait.and.arrow.right")])];
	}
	NSString *group = nil;
	NSMutableArray<CMRow *> *rows = nil;
	for (const WorkEntry &w : kWork)
	{
		if (!group || ![group isEqualToString:@(w.group)])
		{
			if (rows.count) [out addObject:OnlineSection(group, nil, rows)];
			group = @(w.group);
			rows = [NSMutableArray array];
		}
		const int rounds = compat_OnlineWorkRounds(w.id), rank = std::min(rounds / 5, 10);
		NSString *detail = rounds ? [NSString stringWithFormat:@"%s · rank %d (%d round%@)", w.about, rank, rounds, rounds == 1 ? @"" : @"s"] : @(w.about);
		[rows addObject:OnlineRow(@(w.name), detail, [NSString stringWithFormat:@"online work %s", w.id], @(w.symbol))];
	}
	if (rows.count) [out addObject:OnlineSection(group, nil, rows)];
	out.lastObject.footer = @"Pick one: its place goes on the map, the shift starts when you get there. Every task has its blip and route, and the objective says what to do. Each player in a session works on their own; a job (race, heist) ends the shift.";
	// batch 120 (the user: "see all locations of each job (refill etc.) so I can see if the locations make sense")
	[out addObject:OnlineSection(@"Where the jobs go", @"The places the jobs pick their stops from, out of the game's own map: yellow loading yards (restock, meat), green cash machines (ATM refill), white dumpsters (trash, the 900 nearest you).",
	                             @[OnlineRow(@"Show the stops on the map", @"On the pause map; again to hide them", @"online work stops", @"map.fill")])];
	return out;
}

// batch 153 (2026-11-13): the kinds of weapons a session allows (compat online.mm keeps this player's; the game sends them
// to its session's players while it hosts and keeps everyone's player to the ones on: macport_jobs.cpp RULES)
static const char *const kWeaponKindDetail[ONLINE_WEAPON_KINDS] = {
	"Knives, bats, crowbars… (fists always work)", "Handguns and revolvers", "Submachine guns", "Pump, sawed-off, assault shotguns…",
	"Carbines, assault rifles…", "MG, combat MG, Gusenberg", "Sniper and marksman rifles", "RPG, minigun, grenade launcher, railgun…",
	"Grenades, sticky bombs, molotovs, mines…", "The stun gun, the jerry can", "Tanks' cannons, jets' guns and missiles, turrets" };
// The kinds' names (ONLINE_WEAPON_* order), here for the translations (tools/launcher_strings.py reads this file)
static const char *const kWeaponKindName[ONLINE_WEAPON_KINDS] = {
	"Melee weapons", "Pistols", "SMGs", "Shotguns", "Assault rifles", "Machine guns", "Sniper rifles", "Heavy weapons", "Throwables",
	"Stun guns, jerry cans", "Vehicle weapons" };
// "All", "Fists only", "7 of 11 kinds" (whole texts, each translated: the page lists the kinds)
static NSString *WeaponRulesSummary(unsigned allowed)
{
	allowed &= ONLINE_WEAPONS_ALL;
	if (allowed == ONLINE_WEAPONS_ALL) return @"All";
	if (!allowed) return @"Fists only";
	int on = 0;
	for (int k = 0; k < ONLINE_WEAPON_KINDS; k++) on += allowed >> k & 1;
	return [NSString stringWithFormat:@"%d of %d kinds", on, (int)ONLINE_WEAPON_KINDS];
}
// "Not allowed: Heavy weapons · Throwables" (the parts between " · " are translated one by one)
static NSString *WeaponRulesNotAllowed(unsigned allowed)
{
	NSMutableArray<NSString *> *off = [NSMutableArray array];
	for (int k = 0; k < ONLINE_WEAPON_KINDS; k++)
		if (!(allowed >> k & 1)) [off addObject:@(kWeaponKindName[k])];
	return off.count ? [NSString stringWithFormat:@"Not allowed: %@", [off componentsJoinedByString:@" · "]] : @"All";
}
static CMRow *WeaponRulesRow(bool host, bool inSession)
{
	int source = ONLINE_RULES_NONE;
	const unsigned inEffect = online_weapons_in_effect(&source);
	const unsigned mine = online_weapons_allowed();
	CMRow *row;
	if (inSession && source == ONLINE_RULES_SERVER)
		row = OnlineRow(@"Weapons: the server's rules", [NSString stringWithFormat:@"%@ · its operator set them", WeaponRulesNotAllowed(inEffect)], nil, @"shield.lefthalf.filled.badge.checkmark");
	else if (inSession && !host)
		row = OnlineRow(source == ONLINE_RULES_HOST ? @"Weapons: the host's rules" : @"Weapons: every kind",
		                source == ONLINE_RULES_HOST ? WeaponRulesNotAllowed(inEffect) : @"The host allows all · yours count when you host", nil, @"shield.lefthalf.filled.badge.checkmark");
	else
		row = OnlineRow([NSString stringWithFormat:@"Weapons allowed: %@", WeaponRulesSummary(mine)],
		                inSession ? @"In your session, for everyone in it · tap to change" : @"In sessions you host, for everyone in them · tap to change",
		                nil, @"shield.lefthalf.filled.badge.checkmark");
	row.kind = ITEM_PAGE;
	row.page = PAGE_WEAPONRULES;
	return row;
}
static NSArray<CMSection *> *WeaponRulesSections()
{
	int source = ONLINE_RULES_NONE;
	const unsigned inEffect = online_weapons_in_effect(&source);
	const unsigned mine = online_weapons_allowed();
	NSMutableArray<CMSection *> *out = [NSMutableArray array];
	if (source == ONLINE_RULES_HOST || source == ONLINE_RULES_SERVER)
	{
		NSMutableArray<CMRow *> *rows = [NSMutableArray array];
		for (int k = 0; k < ONLINE_WEAPON_KINDS; k++)
			[rows addObject:OnlineRow(@(kWeaponKindName[k]), (inEffect >> k & 1) ? @"Allowed" : @"Not allowed: back to fists", nil,
			                          (inEffect >> k & 1) ? @"checkmark.circle.fill" : @"xmark.circle")];
		CMSection *s = OnlineSection(source == ONLINE_RULES_SERVER ? @"This server's session" : @"This session",
		                             source == ONLINE_RULES_SERVER ? @"Its operator set these (the server's weapons command): everyone in it keeps to them."
		                                                           : @"The host set these: everyone in the session keeps to them.", rows);
		s.counted = NO;
		[out addObject:s];
	}
	NSMutableArray<CMRow *> *rows = [NSMutableArray array];
	for (int k = 0; k < ONLINE_WEAPON_KINDS; k++)
		[rows addObject:OnlineRow(@(kWeaponKindName[k]), @(kWeaponKindDetail[k]), [NSString stringWithFormat:@"ui:weaponrule %d", k],
		                          (mine >> k & 1) ? @"checkmark.circle.fill" : @"circle")];
	[rows addObject:OnlineRow(@"Allow every kind", nil, @"ui:weaponrule all", @"checkmark.circle")];
	[rows addObject:OnlineRow(@"Fists only", nil, @"ui:weaponrule none", @"hand.raised.fill")];
	[out addObject:OnlineSection(@"When you host", @"The kinds of weapons players can use in sessions you host, you too. In their games a weapon of a kind "
	                                               "that isn't ticked goes back to fists (nothing is taken away) and an armed vehicle's guns don't fire. "
	                                               "Games from 13 November 2026 on keep to it. Kept with your Online profile.", rows)];
	return out;
}

// The session's players as rows (the sandbox's Online page; game batch 170: GTA Online's own too): who's the host, each one's id on
// their community server, how this device reaches them; the host's taps kick ("online kick <player>")
static NSMutableArray<CMRow *> *OnlinePlayerRows(bool host, const std::vector<OnlinePlayer> &players, const P2pView &net)
{
	NSMutableArray<CMRow *> *rows = [NSMutableArray array];
	for (const OnlinePlayer &p : players)
	{
		NSString *detail = p.local ? (p.host ? @"You · the host" : @"You") : (p.host ? @"Host" : (host ? @"Tap to kick" : nil));
		// 2026-11-07 (a Chinese server's operator: "player IDs often fail to show up in-game ... we cannot identify the
		// offender's ID to kick or ban them"): each player's id on the community server their game uses (game batch 143:
		// every game sends its own every 3 s), the one its operator lists, kicks and bans by
		if (!p.serverId.empty())
		{
			NSString *ident = [NSString stringWithFormat:@"ID %s", p.serverId.c_str()];
			detail = detail ? [NSString stringWithFormat:@"%@ · %@", detail, ident] : ident;
		}
		// batch 103: how this device reaches the player. p2p.cpp has the name the player's game sent: the game's own since
		// 7 Nov; an older game's was longer than the game shows, so its start is taken when only one name starts so
		const P2pPlayer *reach = nullptr, *start = nullptr;
		int starts = 0;
		for (const P2pPlayer &q : net.players)
		{
			if (p.local || p.name.empty())
				break;
			if (q.name == p.name)
			{
				reach = &q;
				break;
			}
			if (q.name.compare(0, p.name.size(), p.name) == 0)
			{
				start = &q;
				starts++;
			}
		}
		if (!reach && starts == 1)
			reach = start;
		if (reach)
		{
			const P2pPlayer &q = *reach;
			NSString *route = q.route == 1 ? [NSString stringWithFormat:@"directly · %d ms", q.rttMs] : q.route == 2 ? @"through the host"
			                : q.route == 3 ? [NSString stringWithFormat:@"through the server · %d ms", q.rttMs] : @"connecting…";
			detail = detail ? [NSString stringWithFormat:@"%@ · %@", detail, route] : route;
		}
		[rows addObject:OnlineRow(OnlinePlayerTitle(p), detail, host && !p.local ? [NSString stringWithFormat:@"online kick %d", p.index] : nil,
		                          p.host ? @"crown.fill" : @"person.fill")];
	}
	return rows;
}

static NSArray<CMSection *> *OnlineSections()
{
	// 2026-11-21 (game batch 160): Rockstar's own GTA Online (the launcher's checkbox, MACPORT_ONLINE=freemode) isn't story mode.
	// The user (14:53): "the only online thing from the trainer should be the roleplay, the items in hand (wheel) and the ability
	// to change into any clothing variation (outside of just using what is tailored in the clothing stores)": the page has those
	// three (the rank, money and code rows of the morning went; cheat.cpp's "fmrank" stays for tests). The rest of the trainer
	// (Player, Vehicles, Weapons, Teleport, World...) works in this mode as in story mode.
	if (compat_OnlineFreemode())
	{
		const std::string shift = online_work_status();	// game macport_work.cpp: work in its free roam too
		CMRow *work = OnlineRow(@"Work", shift.empty() ? @"Roleplay jobs in free roam: police, paramedic, taxi, bar restock, hunting… Pay goes to your bank."
		                                               : [NSString stringWithFormat:@"On shift: %s", WorkTitle(shift.substr(0, shift.find('|'))).UTF8String],
		                        nil, @"briefcase.fill");
		work.kind = ITEM_PAGE;
		work.page = PAGE_WORK;
		NSMutableArray<CMRow *> *hands = [NSMutableArray array];	// as the touch controls' Inventory wheel (touchpad.mm) and Interaction › Inventory
		for (const auto &h : { std::make_pair("Coffee", "coffee"), std::make_pair("Beer", "beer"), std::make_pair("Bottle in a paper bag", "bottle"),
		                       std::make_pair("Phone call", "phone"), std::make_pair("Phone, texting", "texting"), std::make_pair("Tablet", "tablet"),
		                       std::make_pair("Clipboard", "clipboard"), std::make_pair("Briefcase", "briefcase"), std::make_pair("Cigarette", "cigarette"),
		                       std::make_pair("Joint", "joint"), std::make_pair("Donut", "donut"), std::make_pair("Bagel", "bagel"),
		                       std::make_pair("Sandwich", "sandwich") })
			[hands addObject:OnlineRow(@(h.first), nil, [NSString stringWithFormat:@"hold %s", h.second], @"hand.raised.fill")];
		[hands addObject:OnlineRow(@"Nothing", @"Put it away", @"hold none", @"hand.raised.slash")];
		CMRow *clothes = OnlineRow(@"Clothes", @"Any piece your character's model has, in any of its colours: not only what the stores sell, the mods folder's too",
		                           nil, @"tshirt.fill");
		clothes.kind = ITEM_PAGE;
		clothes.page = PAGE_CLOTHES;
		NSMutableArray<CMSection *> *out = [NSMutableArray array];
		// game batch 170 (2026-11-23, the user: "after editing the character it's done... character name is still player"): the name
		// over the character and in the players' lists (GTA Online's creator sets it too: online.mm compat_OnlineSetName)
		[out addObject:OnlineSection(@"Your name", @"Over your character and in the players' lists. GTA Online's creator sets it too. Players already in your session see a new name from your next session.",
		                             @[OnlineRow([NSString stringWithFormat:@"Name: %s", online_profile_name().c_str()], @"Tap to change it",
		                                         @"ui:rename", @"person.text.rectangle")])];
		// the user on the phone (15:20): "the gta online tab didnt show an invite code when playing as a host for other devices to
		// join": the code friends join this session with (the launcher's GTA ONLINE page › Join)
		if (compat_P2pActive() == 1)
			[out addObject:OnlineSection(@"Your session", @"Other devices join it in the launcher: GTA ONLINE › Join, with this code. Tap to copy it.",
			                             @[OnlineRow([NSString stringWithFormat:@"Your code: %s", p2p_pretty_code(online_session_code(false)).c_str()],
			                                         @"Friends join your session with it", @"ui:copycode", @"number")])];
		// game batch 170 (a tester, 23 Nov: "player IDs cannot be viewed via mods. Also, the host of a private session cannot kick
		// other players"): the session's players as the sandbox's page lists them: the host, each one's id on their community
		// server (their games send them: macport_jobs.cpp TAG), how this device reaches them; the host taps one to kick them
		std::string fmState;
		bool fmHost = false;
		std::vector<OnlinePlayer> fmPlayers;
		online_session_parse(&fmState, &fmHost, &fmPlayers);
		if (fmState == "session" && !fmPlayers.empty())
		{
			CMSection *players = OnlineSection(@"Players", fmHost ? @"You host this session: tap a player to kick them from it." : nil,
			                                   OnlinePlayerRows(fmHost, fmPlayers, compat_P2pActive() == 1 ? p2p_view() : P2pView()));
			players.counted = NO;
			[out addObject:players];
		}
		// the user on the phone (16:05): "cannot change rank via the trainer": the rank rows of the morning, back
		NSMutableArray<CMRow *> *rank = [NSMutableArray array];
		for (int r : { 1, 10, 25, 50, 100, 120, 250, 500, 1000, 8000 })
			[rank addObject:OnlineRow([NSString stringWithFormat:@"Rank %d", r], nil, [NSString stringWithFormat:@"fmrank %d", r], @"star.circle")];
		[out addObject:OnlineSection(@"Rank", @"Your character's rank: its RP set to where that rank starts. Saved with your character on this device.", rank)];
		[out addObject:OnlineSection(@"Roleplay", @"GTA Online's own jobs are on the phone: Quick Job, or the Jobs app.", @[work])];
		[out addObject:OnlineSection(@"In your hands", @"As the game's people carry them, walking about with them. The touch controls' Inventory button has them on a wheel too.", hands)];
		[out addObject:OnlineSection(@"Clothes", @"Worn at once. GTA Online's clothes stores sell only their own.", @[clothes])];
		return out;
	}
	if (compat_OnlineMode() == 0)
		return @[OnlineSection(@"GTA Online", @"The sandbox: your Online character, no story, the trainer, and sessions with other players. Exit Game, then pick GTA Online in the launcher.",
		                       @[OnlineRow(@"This is story mode", @"GTA Online starts from the launcher", nil, @"info.circle")])];
	std::string state;
	bool host = false;
	std::vector<OnlinePlayer> players;
	online_session_parse(&state, &host, &players);
	const P2pView net = compat_P2pActive() == 1 ? p2p_view() : P2pView();	// batch 103: players on other networks
	NSMutableArray<CMSection *> *out = [NSMutableArray array];
	NSMutableArray<CMRow *> *session = [NSMutableArray array];
	const bool inSession = state == "session";
	const bool p2p = compat_P2pActive() == 1;
	if (state == "connecting")
		[session addObject:OnlineRow(@"Connecting…", @"Joining or opening a session", nil, @"antenna.radiowaves.left.and.right")];
	else if (!inSession && (net.join == 1 || net.join == 2))	// p2p.cpp looking for the host
	{
		[session addObject:OnlineRow([NSString stringWithFormat:@"Joining %s…", net.code.c_str()], net.join == 2 ? @"Found the host" : @"Looking for the host",
		                             nil, @"antenna.radiowaves.left.and.right")];
		[session addObject:OnlineRow(@"Stop joining", @"Back to free roam on your own", @"online leave", @"xmark.circle")];
	}
	else if (!inSession)
	{
		[session addObject:OnlineRow(@"Open your session", p2p ? @"Friends anywhere join you with your code" : @"Others can join you with your invite, or from Nearby",
		                             @"online host", @"person.2.fill")];
		if (p2p)
			[session addObject:OnlineRow(@"Join with a code", @"The code a friend read out or sent you", @"ui:joincode", @"keyboard")];
		[session addObject:OnlineRow(@"Join from the clipboard", p2p ? @"A code or an invite a friend sent, copied" : @"Copy a friend's invite first",
		                             @"ui:joinclipboard", @"doc.on.clipboard")];
		if (p2p)
			[session addObject:OnlineRow([NSString stringWithFormat:@"Your code: %s", p2p_pretty_code(online_session_code(false)).c_str()],
			                             @"Friends join your sessions with it · tap for a new one (the old one stops working)", @"ui:newcode", @"number")];
		[session addObject:OnlinePasswordRow()];	// 2026-11-01
	}
	else
	{
		if (host && !net.code.empty())
			[session addObject:OnlineRow([NSString stringWithFormat:@"Code %s", net.code.c_str()], @"Friends type it in Join · tap to copy", @"ui:copycode", @"number")];
		if (host && p2p && !online_server().empty())	// 2026-10-31: the community server's list (launcher › Settings › GTA Online)
			[session addObject:OnlineRow(online_listed() ? @"Listed on the server: on" : @"Listed on the server: off",
			                             @"Its list shows your session (your name, code, players) to everyone using it · tap to change", @"ui:togglelisted", @"list.bullet")];
		if (host)
			[session addObject:OnlinePasswordRow()];	// 2026-11-01
#if TARGET_OS_IPHONE
		[session addObject:OnlineRow(@"Send the invite", @"Messages, Discord, …: they join with it", @"ui:shareinvite", @"square.and.arrow.up")];
#endif
		[session addObject:OnlineRow(@"Copy the invite", @"For a friend to paste into Join", @"ui:copyinvite", @"doc.on.doc")];
		// 2026-11-01: a message to everyone (the game's chat box shows it; T on a keyboard opens the box itself)
		[session insertObject:OnlineRow(@"Chat", @"A message to everyone in the session · nothing keeps it", @"ui:chat", @"bubble.left.fill") atIndex:0];
		[session addObject:OnlineRow(@"Leave the session", @"Back to free roam on your own", @"online leave", @"rectangle.portrait.and.arrow.right")];
	}
	NSString *status = !inSession ? @"Free roam, on your own." :
		[NSString stringWithFormat:@"%@ · %lu player%@.", host ? @"Hosting" : @"In a session", (unsigned long)players.size(), players.size() == 1 ? @"" : @"s"];
	NSString *reach;
	if (p2p)
	{
		// how players elsewhere reach this device, how joining goes, or why it didn't work (p2p.cpp)
		reach = net.status.empty() ? @"" : [@" " stringByAppendingString:@(net.status.c_str())];
		if (net.join == -1)
			reach = [@" Couldn't join:" stringByAppendingString:reach];
		status = [status stringByAppendingString:!net.server.empty() ?
			[NSString stringWithFormat:@" Sessions run on players' own devices: friends join with the host's code; the community server \"%@\" finds the host at once "
			                           "and connects players whose networks can't reach each other; on the same Wi-Fi, Nearby in the launcher.",
			                           @(net.server.c_str()) ?: @"?"] :
			@" Sessions run on players' own devices, no servers: friends anywhere join with the host's code "
			 "(the BitTorrent DHT finds the host), on the same Wi-Fi from Nearby in the launcher."];
	}
	else
	{
		// the router: whether players on other networks can reach this device (online.mm's port mapping)
		const std::string info = online_session_info();
		const size_t at = info.find("public=");
		const std::string pub = at == std::string::npos ? "" : info.substr(at + 7, info.find('\n', at) - at - 7);
		reach = pub == "waiting" ? @" Asking the router to let players elsewhere in…" :
			pub.empty() || pub == "none" ? @" Players elsewhere can't reach this device: its router didn't open a port (UPnP or NAT-PMP is off, or this is mobile data). On the same Wi-Fi it works." :
			[NSString stringWithFormat:@" The router opened a port: players elsewhere reach this device at %s with the invite.", pub.c_str()];
		status = [status stringByAppendingString:@" Sessions run on players' own devices: on the same Wi-Fi others find them in the launcher's GTA Online page; elsewhere they need the invite."];
	}
	// batch 153 (2026-11-13; the user: "set weapon permissions (allow only some of the weapons) for only certain ones in the
	// server/session (for the host)"): the kinds of weapons in the player's sessions, or the host's or the server's rules
	if (inSession || (state != "connecting" && net.join != 1 && net.join != 2))
	{
		CMRow *weapons = WeaponRulesRow(host, inSession);
		[session insertObject:weapons atIndex:inSession ? session.count - 1 : session.count];	// in one: before Leave
	}
	[out addObject:OnlineSection(@"Session", [status stringByAppendingString:reach], session)];
	if (inSession)
	{
		NSMutableArray<CMRow *> *rows = OnlinePlayerRows(host, players, net);
		CMSection *s = OnlineSection(@"Players", nil, rows);
		s.counted = NO;
		[out addObject:s];
		// 2026-11-02 (game batch 120; the user: "in-game real-time mic toggle (or push-to-talk button), mute player
		// button"): the microphone and each player's voice. Since game batch 124 the talk mode is the launcher's (the
		// user: "in the launcher settings in GTA Online section and not 2 buttons in the game"): shown, not changed here
		NSMutableArray<CMRow *> *voice = [NSMutableArray array];
		if (compat_VoiceMicOn())
			[voice addObject:OnlineRow([NSString stringWithFormat:@"Microphone: %s", voice_talk_mode_name(compat_VoiceTalkMode())],
			                           compat_VoiceTalkMode() == VOICE_TALK_TOGGLE ? @"Tap Talk (N on a keyboard) to start talking, again to stop · launcher: Settings › GTA Online"
			                                                                       : @"Only while Talk is held (N on a keyboard) · launcher: Settings › GTA Online",
			                           nil, @"mic.fill")];
		else
			[voice addObject:OnlineRow(@"Microphone: off", @"Turned on in the launcher: Settings › GTA Online › Voice Chat Microphone", nil, @"mic.slash.fill")];
		for (const OnlinePlayer &p : players)
			if (!p.local)
				[voice addObject:OnlineRow(OnlinePlayerTitle(p), p.muted ? @"Muted · tap to hear them" : @"Heard · tap to mute",
				                           [NSString stringWithFormat:@"online mute %d", p.index], p.muted ? @"speaker.slash.fill" : @"speaker.wave.2.fill")];
		CMSection *v = OnlineSection(@"Voice chat", nil, voice);
		v.counted = NO;
		[out addObject:v];
	}
	// 2026-10-30 (testers: "better joining status logging"): what the last join did, step by step with its times
	// (p2p.cpp JoinNote, the game's own steps through compat_P2pJoinNote), the latest 8 lines; Copy for a report
	const std::vector<std::string> log = p2p_join_log();
	if (!log.empty())
	{
		NSMutableArray<CMRow *> *rows = [NSMutableArray array];
		for (size_t i = log.size() > 8 ? log.size() - 8 : 0; i < log.size(); i++)
		{
			NSString *line = @(log[i].c_str());
			const NSRange gap = [line rangeOfString:@" s  "];
			NSString *when = gap.location == NSNotFound ? nil : [[line substringToIndex:gap.location + 2] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
			NSString *what = gap.location == NSNotFound ? line : [line substringFromIndex:NSMaxRange(gap)];
			[rows addObject:OnlineRow(what, when, nil, i + 1 == log.size() ? @"clock.fill" : @"clock")];
		}
		[rows addObject:OnlineRow(@"Copy the joining log", @"All of it, for a report", @"ui:copyjoinlog", @"doc.on.doc")];
		CMSection *s = OnlineSection(@"Joining", nil, rows);
		s.counted = NO;
		[out addObject:s];
	}
	// 2026-10-30 (the user: "joined player cannot run any mission from his trainer"): in a session only its host starts jobs
	const bool guest = (inSession || state == "connecting") && !host;
	CMRow *jobs = OnlineRow(@"Jobs", guest ? @"Only the session's host starts jobs: theirs take everyone along" : @"Races, deathmatches, survivals, contact missions",
	                        nil, @"flag.checkered");	// 2026-10-29
	jobs.kind = ITEM_PAGE;
	jobs.page = PAGE_JOBS;
	// 2026-10-31 (the user: "Passive mode toggle for the non-host player (so they don't get griefed on)"): game batch 107
	CMRow *passive = OnlineRow(@"Passive mode", @"In a session: nothing hurts you and other players pass through you, but you can't use weapons",
	                           nil, @"shield.lefthalf.filled");
	passive.kind = ITEM_TOGGLE;
	passive.bit = TR_PASSIVE;
	NSMutableArray<CMRow *> *play = [NSMutableArray array];
	// 2026-10-31 (game batch 108, the user: "make it so that the host can cancel the job/mission via the trainer (everyone
	// leaves into freemode again)"): the job under way first, the host's (or a lone player's) to cancel
	const std::string job = online_job_status();
	if (!job.empty())
		[play addObject:guest ? OnlineRow([NSString stringWithFormat:@"Leave %s", job.c_str()], @"You go back to free roam; the others play on (yours: everyone goes back)", @"online job quit", @"rectangle.portrait.and.arrow.right")
		                      : OnlineRow([NSString stringWithFormat:@"Cancel %s", job.c_str()], inSession ? @"Everyone in it goes back to free roam" : @"Back to free roam where you were",
		                                  @"online job quit", @"xmark.octagon.fill")];
	// 2026-11-01 (game batch 115): work in free roam, every player in a session too
	const std::string shift = online_work_status();
	CMRow *work = OnlineRow(@"Work", shift.empty() ? @"Roleplay jobs in free roam: police, paramedic, taxi, bar restock, hunting…"
	                                               : [NSString stringWithFormat:@"On shift: %s", WorkTitle(shift.substr(0, shift.find('|'))).UTF8String],
	                        nil, @"briefcase.fill");
	work.kind = ITEM_PAGE;
	work.page = PAGE_WORK;
	[play addObjectsFromArray:@[jobs, work, passive]];
	[out insertObject:OnlineSection(@"Play", nil, play) atIndex:0];
	// 2026-11-02 (game batch 121): the character's saved looks, the colour of its name over it
	CMRow *outfits = OnlineRow(@"Outfits", @"Save what you're wearing, step through the saved looks", nil, @"tshirt.fill");
	outfits.kind = ITEM_PAGE;
	outfits.page = PAGE_OUTFITS;
	CMRow *colour = OnlineRow([NSString stringWithFormat:@"Name colour: %s", online_name_colour_name(compat_OnlineNameColour())],
	                          @"Your name over you, as the others in a session see it", nil, @"paintpalette.fill");
	colour.kind = ITEM_PAGE;
	colour.page = PAGE_NAMECOLOUR;
	[out addObject:OnlineSection(@"Character", nil, @[OnlineRow(@"Edit your character", @"Heritage, features, look, apparel", @"online creator", @"person.crop.circle"),
	                                                  outfits, colour])];
	return out;
}

// ---------------------------------------------------------------- Outfits, name colour (2026-11-02, game batch 121)
// The user: "online outfit favorite list (save an online character look, so it can be scrolled thru)": Save what you're
// wearing (the game reads the character's look: "online outfit save", online.mm keeps it), Next / Previous outfit step
// through the saved ones for the character's model, each worn with a tap ("online outfit wear <look>": the character's
// own look from then on) and taken off the list with a swipe (the Mac: a right-click). And "change name color above the
// player in online - basic colors of the rainbow": the game sends it to the session's players (macport_jobs.cpp).
static int s_outfitWorn = -1;	// the outfit last worn from here (online_outfits' index): Next / Previous go on from it
static bool IsOutfitCode(NSString *code) { return [code hasPrefix:@"online outfit wear "]; }
static int OutfitIndex(NSString *code)	// the saved outfit a row wears (by its look)
{
	const std::vector<OnlineOutfit> all = online_outfits();
	for (size_t i = 0; i < all.size(); i++)
		if ([code isEqualToString:[@"online outfit wear " stringByAppendingString:@(all[i].look.c_str())]])
			return (int)i;
	return -1;
}
static NSArray<CMSection *> *OutfitSections()
{
	if (compat_OnlineMode() == 0)
		return @[OnlineSection(@"Outfits", @"Your Online character's looks: GTA Online starts from the launcher.", @[])];
	const std::vector<OnlineOutfit> all = online_outfits();
	const bool female = online_character_female();
	NSMutableArray<CMRow *> *rows = [NSMutableArray array];
	for (size_t i = 0; i < all.size(); i++)
		if (all[i].female == female)
			[rows addObject:OnlineRow(@(all[i].name.c_str()), [NSString stringWithFormat:@"Saved %s%@", all[i].saved.c_str(), (int)i == s_outfitWorn ? @" · worn" : @""],
			                          [@"online outfit wear " stringByAppendingString:@(all[i].look.c_str())], (int)i == s_outfitWorn ? @"checkmark.circle.fill" : @"tshirt")];
	NSMutableArray<CMRow *> *top = [NSMutableArray arrayWithObject:OnlineRow(@"Save what you're wearing", @"Clothes, hair, hats, glasses: a new outfit at the end of the list",
	                                                                         @"online outfit save", @"plus.circle.fill")];
	if (rows.count > 1)
	{
		[top addObject:OnlineRow(@"Next outfit", @"The one after the last you wore from here", @"ui:outfitnext", @"chevron.right.circle")];
		[top addObject:OnlineRow(@"Previous outfit", nil, @"ui:outfitprev", @"chevron.left.circle")];
	}
#if TARGET_OS_IPHONE
	NSString *how = @"Tap one to wear it: it's your character's look from then on (Edit your character keeps it). Swipe one to the left to take it off the list.";
#else
	NSString *how = @"Pick one to wear it: it's your character's look from then on (Edit your character keeps it). Right-click one to take it off the list.";
#endif
	CMSection *saved = OnlineSection(@"Saved", rows.count ? how : @"None yet: put clothes on in Edit your character or the Player page's Clothes, then save them here.", rows);
	saved.counted = rows.count > 0;
	return @[OnlineSection(nil, nil, top), saved];
}
// Next / Previous: the saved outfit after (before) the last worn, of the character's model; a note for the panel's line
static NSString *OutfitStep(int d)
{
	const std::vector<OnlineOutfit> all = online_outfits();
	const bool female = online_character_female();
	const int n = (int)all.size();
	int i = s_outfitWorn >= 0 && s_outfitWorn < n ? s_outfitWorn : (d > 0 ? -1 : n);
	for (int k = 0; k < n; k++)
	{
		i = (i + d + n) % n;
		if (all[(size_t)i].female != female)
			continue;
		s_outfitWorn = i;
		os_unfair_lock_lock(&s_lock);
		s_commands.push_back("online outfit wear " + all[(size_t)i].look);
		os_unfair_lock_unlock(&s_lock);
#if TARGET_OS_IPHONE
		return [NSString stringWithFormat:@"%s: on as you go back to the game", all[(size_t)i].name.c_str()];
#else
		return [NSString stringWithFormat:@"%s on", all[(size_t)i].name.c_str()];
#endif
	}
	return @"No saved outfits for this character";
}
static NSArray<CMSection *> *NameColourSections()
{
	const int now = compat_OnlineNameColour();
	NSMutableArray<CMRow *> *rows = [NSMutableArray array];
	for (int c = 0; c < ONLINE_NAME_COLOURS; c++)
		[rows addObject:OnlineRow(@(online_name_colour_name(c)), c == now ? @"Your name's colour" : nil,
		                          [NSString stringWithFormat:@"ui:namecolour %d", c], c == now ? @"checkmark.circle.fill" : @"circle.fill")];
	return @[OnlineSection(@"Name colour", @"The colour of your name over you, as the other players in a session see it (theirs as they picked them). Kept with your Online profile.", rows)];
}

// A code or invite for the game to join with (batch 103: "online join" waits for p2p.cpp to find the host)
static void OnlineJoin(const std::string &target)
{
	os_unfair_lock_lock(&s_lock);
	s_commands.push_back("online join " + target);
	os_unfair_lock_unlock(&s_lock);
}

// "Join with a code": what the player typed (the prompt is each platform's), the session's password if it has one; a note
// for the panel's line
static NSString *OnlineJoinTyped(NSString *typed, NSString *password)
{
	const std::string target = p2p_read_target(typed.UTF8String);
	if (target.empty())
		return typed.length ? @"That isn't a session code" : nil;
	online_set_join_password(password.UTF8String ?: "");
	OnlineJoin(target);
	return [NSString stringWithFormat:@"Joining %s…", p2p_target_code(target).c_str()];
}

// What a "ui:" row does; true if it was one. A message for the panel's line comes back in *note.
static bool OnlineUiAction(NSString *code, NSString **note)
{
	if (![code hasPrefix:@"ui:"]) return false;
	const std::string message = online_invite_message();
	if ([code isEqualToString:@"ui:copyinvite"] || [code isEqualToString:@"ui:copycode"])
	{
		const bool codeOnly = [code isEqualToString:@"ui:copycode"];
		const std::string text = codeOnly ? p2p_target_code(online_current_invite()) : message;
		if (text.empty()) { *note = codeOnly ? @"No code yet" : @"No invite yet"; return true; }
#if TARGET_OS_IPHONE
		UIPasteboard.generalPasteboard.string = @(text.c_str());
#else
		[NSPasteboard.generalPasteboard clearContents];
		[NSPasteboard.generalPasteboard setString:@(text.c_str()) forType:NSPasteboardTypeString];
#endif
		*note = codeOnly ? [NSString stringWithFormat:@"Code %s copied", text.c_str()] : @"Invite copied";
	}
	else if ([code isEqualToString:@"ui:copyjoinlog"])	// 2026-10-30
	{
		std::string text = "GTA V joining log\n";
		for (const std::string &l : p2p_join_log()) text += l + "\n";
#if TARGET_OS_IPHONE
		UIPasteboard.generalPasteboard.string = @(text.c_str());
#else
		[NSPasteboard.generalPasteboard clearContents];
		[NSPasteboard.generalPasteboard setString:@(text.c_str()) forType:NSPasteboardTypeString];
#endif
		*note = @"Joining log copied";
	}
	else if ([code hasPrefix:@"ui:namecolour "])	// 2026-11-02 (game batch 121): the game sends it on to the session
	{
		online_set_name_colour([code substringFromIndex:14].intValue);
		*note = [NSString stringWithFormat:@"Your name: %s", online_name_colour_name(compat_OnlineNameColour())];
	}
	else if ([code hasPrefix:@"ui:weaponrule "])	// batch 153: the kinds of weapons in the player's sessions (the game sends them on)
	{
		NSString *arg = [code substringFromIndex:14];
		unsigned allowed = online_weapons_allowed();
		if ([arg isEqualToString:@"all"]) allowed = ONLINE_WEAPONS_ALL;
		else if ([arg isEqualToString:@"none"]) allowed = 0;
		else allowed ^= 1u << std::clamp(arg.intValue, 0, ONLINE_WEAPON_KINDS - 1);
		online_set_weapons_allowed(allowed);
		*note = [NSString stringWithFormat:@"Weapons in your sessions: %@", WeaponRulesSummary(allowed)];
	}
	else if ([code isEqualToString:@"ui:outfitnext"] || [code isEqualToString:@"ui:outfitprev"])
		*note = OutfitStep([code isEqualToString:@"ui:outfitnext"] ? 1 : -1);
	else if ([code isEqualToString:@"ui:heistexamples"])	// 2026-10-31 (game batch 107): the built-in heists as files to start from
		*note = heist_write_examples().empty() ? @"Couldn't write the example heists" : @"Written to Online/heists/examples";
	else if ([code isEqualToString:@"ui:togglelisted"])	// 2026-10-31: the community server's list
	{
		online_set_listed(!online_listed());
		*note = online_listed() ? @"Your session is in the server's list" : @"Your session is out of the server's list";
	}
	else if ([code isEqualToString:@"ui:newcode"])	// batch 103: the old code stops working
		*note = [NSString stringWithFormat:@"New code: %s", p2p_pretty_code(online_session_code(true)).c_str()];
	else if ([code isEqualToString:@"ui:joinclipboard"])
	{
#if TARGET_OS_IPHONE
		NSString *text = UIPasteboard.generalPasteboard.string;
#else
		NSString *text = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
#endif
		const std::string invite = online_extract_invite(text.UTF8String);
		if (invite.empty()) { *note = @"No code or invite on the clipboard"; return true; }
		online_set_join_password("");	// 2026-11-01: a session with a password: Join with a code has its field
		OnlineJoin(invite);
		*note = @"Joining…";
	}
	return true;
}

// ---------------------------------------------------------------- Upgrades (2026-10-29, game batch 101)
// The user: "car upgrades in the trainer too, one by one". The vehicle the player is in, as the game described it
// (macport_vehmods.cpp): its slots with their parts' names, turbo and xenons, wheels, tint, plate, paint, livery. A pick
// is a trainer command; until the game applies it (iOS: when the game runs again) it shows from s_modPending.
struct VMSlot { int type; std::string name; int current; std::vector<std::string> parts; };
struct VMToggle { int type; std::string name; bool on; };
struct VMInfo
{
	std::string vehicle;
	bool bike = false;
	std::vector<VMSlot> slots;
	std::vector<VMToggle> toggles;
	int wheels = -1, tint = -1, plate = -1, paint1 = -1, paint2 = -1, liveries = 0, livery = -1;
	unsigned wheelTypes = 0;	// the types with rims in this game (0: not told, all shown)
	uint32_t model = 0;			// 2026-11-05 (game batch 135): its model and all a preset keeps (`vpreset` puts it back)
	std::string preset;
};
static std::vector<std::string> SplitTabs(const std::string &line)
{
	std::vector<std::string> f;
	size_t at = 0;
	for (;;)
	{
		const size_t tab = line.find('\t', at);
		f.push_back(line.substr(at, tab == std::string::npos ? std::string::npos : tab - at));
		if (tab == std::string::npos) return f;
		at = tab + 1;
	}
}
static VMInfo VehicleMods()
{
	os_unfair_lock_lock(&s_lock);
	const std::string list = s_vehmods;
	const std::map<std::string, int> pending = s_modPending;
	os_unfair_lock_unlock(&s_lock);
	VMInfo v;
	auto picked = [&](const std::string &key, int value) { auto it = pending.find(key); return it == pending.end() ? value : it->second; };
	size_t at = 0;
	while (at < list.size())
	{
		size_t end = list.find('\n', at);
		if (end == std::string::npos) end = list.size();
		const std::vector<std::string> f = SplitTabs(list.substr(at, end - at));
		at = end + 1;
		const std::string &k = f[0];
		if (k == "vehicle" && f.size() >= 3) { v.vehicle = f[1]; v.bike = f[2] == "1"; }
		else if (k == "mod" && f.size() >= 4)
		{
			VMSlot m{ atoi(f[1].c_str()), f[2], 0, {} };
			m.current = picked("mod " + f[1], atoi(f[3].c_str()));
			m.parts.assign(f.begin() + 4, f.end());
			v.slots.push_back(m);
		}
		else if (k == "toggle" && f.size() >= 4) v.toggles.push_back({ atoi(f[1].c_str()), f[2], picked("toggle " + f[1], atoi(f[3].c_str())) != 0 });
		else if (k == "wheels" && f.size() >= 2) v.wheels = picked("wheels", atoi(f[1].c_str()));
		else if (k == "wheeltypes" && f.size() >= 2) v.wheelTypes = (unsigned)strtoul(f[1].c_str(), NULL, 10);
		else if (k == "tint" && f.size() >= 2) v.tint = picked("tint", atoi(f[1].c_str()));
		else if (k == "plate" && f.size() >= 2) v.plate = picked("plate", atoi(f[1].c_str()));
		else if (k == "paint" && f.size() >= 3) { v.paint1 = picked("paint1", atoi(f[1].c_str())); v.paint2 = picked("paint2", atoi(f[2].c_str())); }
		else if (k == "livery" && f.size() >= 3) { v.liveries = atoi(f[1].c_str()); v.livery = picked("livery", atoi(f[2].c_str())); }
		else if (k == "preset" && f.size() >= 3) { v.model = (uint32_t)strtoul(f[1].c_str(), NULL, 10); v.preset = f[2]; }
	}
	return v;
}

// ---------------------------------------------------------------- car presets (2026-11-05, game batch 135)
// The user: "preset mode for your car cuz its annoying having to tune it every time". A preset is the whole car as the
// game describes it (every part, the paints, the wheels, the plate, the lights; macport_vehmods.cpp MacportPresetString),
// saved by model in Documents/Rockstar Games/GTA V/vehicle_presets.json and put back on with one tap (`vpreset`). One
// preset a model can be marked for the spawner: every car of that model the trainer spawns gets it.
static NSString *PresetsPath(void)
{
	return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/Rockstar Games/GTA V/vehicle_presets.json"];
}
static NSMutableArray<NSMutableDictionary *> *LoadPresets(void)
{
	NSMutableArray<NSMutableDictionary *> *out = [NSMutableArray array];
	NSData *d = [NSData dataWithContentsOfFile:PresetsPath()];
	id j = d ? [NSJSONSerialization JSONObjectWithData:d options:NSJSONReadingMutableContainers error:nil] : nil;
	NSArray *list = [j isKindOfClass:NSDictionary.class] ? j[@"presets"] : nil;
	for (id p in [list isKindOfClass:NSArray.class] ? list : @[])
		if ([p isKindOfClass:NSMutableDictionary.class] && [p[@"data"] isKindOfClass:NSString.class] && [p[@"id"] isKindOfClass:NSString.class])
			[out addObject:p];
	return out;
}
// the spawner's presets, for the game thread (compat_SetTrainerVehicleMods)
static void PresetsChanged(NSArray<NSDictionary *> *all)
{
	std::map<uint32_t, std::string> spawn;
	for (NSDictionary *p in all)
		if ([p[@"spawn"] boolValue]) spawn[(uint32_t)[p[@"model"] unsignedLongLongValue]] = [p[@"data"] UTF8String];
	os_unfair_lock_lock(&s_lock);
	s_spawnPresets = spawn;
	os_unfair_lock_unlock(&s_lock);
}
static void SavePresets(NSArray<NSDictionary *> *all)
{
	[NSFileManager.defaultManager createDirectoryAtPath:PresetsPath().stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
	NSData *d = [NSJSONSerialization dataWithJSONObject:@{ @"format": @1, @"presets": all } options:NSJSONWritingPrettyPrinted error:nil];
	[d writeToFile:PresetsPath() atomically:YES];
	PresetsChanged(all);
}
static void LoadPresetsOnce(void)	// the spawner's marks from the start, before the Upgrades page was ever opened
{
	static dispatch_once_t once;
	dispatch_once(&once, ^{ @autoreleasepool { PresetsChanged(LoadPresets()); } });	// the game's thread may be the first
}
static NSArray<NSDictionary *> *PresetsFor(uint32_t model)
{
	NSMutableArray *out = [NSMutableArray array];
	for (NSDictionary *p in LoadPresets())
		if ((uint32_t)[p[@"model"] unsignedLongLongValue] == model) [out addObject:p];
	return out;
}
static NSDictionary *PresetWithId(NSString *ident)
{
	for (NSDictionary *p in LoadPresets()) if ([p[@"id"] isEqualToString:ident]) return p;
	return nil;
}
static void PresetSave(const VMInfo &v, NSString *name)
{
	NSMutableArray *all = LoadPresets();
	[all addObject:[@{ @"id": NSUUID.UUID.UUIDString, @"name": name, @"model": @(v.model), @"vehicle": @(v.vehicle.c_str()),
	                   @"data": @(v.preset.c_str()), @"spawn": @NO } mutableCopy]];
	SavePresets(all);
}
static void PresetEdit(NSString *ident, void (^change)(NSMutableArray<NSMutableDictionary *> *all, NSMutableDictionary *p))
{
	NSMutableArray<NSMutableDictionary *> *all = LoadPresets();
	for (NSMutableDictionary *p in all)
		if ([p[@"id"] isEqualToString:ident]) { change(all, p); break; }
	SavePresets(all);
}
static void PresetRename(NSString *ident, NSString *name) { PresetEdit(ident, ^(NSMutableArray *, NSMutableDictionary *p) { p[@"name"] = name; }); }
static void PresetDelete(NSString *ident) { PresetEdit(ident, ^(NSMutableArray *all, NSMutableDictionary *p) { [all removeObject:p]; }); }
static void PresetSetSpawn(NSString *ident, bool on)	// one a model: marking it takes the mark off the others
{
	PresetEdit(ident, ^(NSMutableArray<NSMutableDictionary *> *all, NSMutableDictionary *p) {
		if (on) for (NSMutableDictionary *o in all) if ([o[@"model"] isEqual:p[@"model"]]) o[@"spawn"] = @NO;
		p[@"spawn"] = @(on);
	});
}
static void PresetPutOn(NSDictionary *p)
{
	os_unfair_lock_lock(&s_lock);
	s_commands.push_back(std::string("vpreset ") + [p[@"data"] UTF8String]);
	os_unfair_lock_unlock(&s_lock);
}
static NSString *PresetDefaultName(const VMInfo &v)
{
	return [NSString stringWithFormat:@"%s %lu", v.vehicle.c_str(), (unsigned long)PresetsFor(v.model).count + 1];
}
static bool ArmouryPicked(const char *code);	// the Attachments pages (below)
// A pick on an Upgrades page: what it will be once the game has it (true: the page shows it now)
static bool ModPicked(NSString *code)
{
	int a = 0, b = 0;
	char verb[16] = "";
	const int n = sscanf(code.UTF8String, "%15s %d %d", verb, &a, &b);
	std::string key;
	int value = a;
	if (!strcmp(verb, "vmod") && n == 3) { key = "mod " + std::to_string(a); value = b; }
	else if (!strcmp(verb, "vtoggle") && n == 3) { key = "toggle " + std::to_string(a); value = b; }
	else if (!strcmp(verb, "vpaint") && n == 3) { key = a == 1 ? "paint1" : "paint2"; value = b; }
	else if (!strcmp(verb, "vwheels") && n >= 2) key = "wheels";
	else if (!strcmp(verb, "vtint") && n >= 2) key = "tint";
	else if (!strcmp(verb, "vplate") && n >= 2) key = "plate";
	else if (!strcmp(verb, "vlivery") && n >= 2) key = "livery";
	else if (!strcmp(verb, "wear") || !strcmp(verb, "wearprop"))	// 2026-10-30: the Clothes pages' picks
	{
		int c = 0, d = 0, t = 0;
		if (sscanf(code.UTF8String, "%15s %d %d %d", verb, &c, &d, &t) != 4) return false;
		const bool prop = !strcmp(verb, "wearprop");
		os_unfair_lock_lock(&s_lock);
		s_clothesPending[(prop ? "prop " : "comp ") + std::to_string(c)] = d;
		s_clothesPending[(prop ? "ptex " : "tex ") + std::to_string(c)] = t;
		os_unfair_lock_unlock(&s_lock);
		return true;
	}
	else if (!strcmp(verb, "wcomp") || !strcmp(verb, "wtint"))	// 2026-10-30: the Attachments pages' picks
		return ArmouryPicked(code.UTF8String);
	else return !strcmp(verb, "vupgrade");
	os_unfair_lock_lock(&s_lock);
	s_modPending[key] = value;
	os_unfair_lock_unlock(&s_lock);
	return true;
}
static const struct { int index; const char *name; } kWheelTypes[] = {
	{ 0, "Sport" }, { 1, "Muscle" }, { 2, "Lowrider" }, { 3, "SUV" }, { 4, "Offroad" }, { 5, "Tuner" }, { 7, "High End" },
	{ 8, "Benny's Original" }, { 9, "Benny's Bespoke" }, { 10, "Open Wheel" }, { 11, "Street" }, { 12, "Track" }, { 6, "Bike Wheels" } };
static const struct { int index; const char *name; } kTints[] = {
	{ 0, "None" }, { 3, "Light Smoke" }, { 2, "Dark Smoke" }, { 5, "Limo" }, { 1, "Pure Black" }, { 6, "Green" } };
static const struct { int index; const char *name; } kPlates[] = {
	{ 0, "Blue on White 1" }, { 3, "Blue on White 2" }, { 4, "Blue on White 3" }, { 2, "Yellow on Blue" }, { 1, "Yellow on Black" },
	{ 5, "North Yankton" } };
// The game's vehicle colours (carcols' palette, by index), as Los Santos Customs groups them
static const struct { const char *group; int index; const char *name; } kPaints[] = {
	{ "Metallic", 0, "Black" }, { "Metallic", 1, "Graphite Black" }, { "Metallic", 2, "Black Steel" }, { "Metallic", 3, "Dark Silver" },
	{ "Metallic", 4, "Silver" }, { "Metallic", 5, "Blue Silver" }, { "Metallic", 6, "Steel Gray" }, { "Metallic", 7, "Shadow Silver" },
	{ "Metallic", 8, "Stone Silver" }, { "Metallic", 9, "Midnight Silver" }, { "Metallic", 10, "Gun Metal" }, { "Metallic", 11, "Anthracite Gray" },
	{ "Metallic", 27, "Red" }, { "Metallic", 28, "Torino Red" }, { "Metallic", 29, "Formula Red" }, { "Metallic", 30, "Blaze Red" },
	{ "Metallic", 31, "Graceful Red" }, { "Metallic", 32, "Garnet Red" }, { "Metallic", 33, "Desert Red" }, { "Metallic", 34, "Cabernet Red" },
	{ "Metallic", 35, "Candy Red" }, { "Metallic", 150, "Lava Red" }, { "Metallic", 36, "Sunrise Orange" }, { "Metallic", 38, "Orange" },
	{ "Metallic", 37, "Classic Gold" }, { "Metallic", 88, "Taxi Yellow" }, { "Metallic", 89, "Race Yellow" }, { "Metallic", 91, "Yellow Bird" },
	{ "Metallic", 92, "Lime" }, { "Metallic", 49, "Dark Green" }, { "Metallic", 50, "Racing Green" }, { "Metallic", 51, "Sea Green" },
	{ "Metallic", 52, "Olive Green" }, { "Metallic", 53, "Green" }, { "Metallic", 54, "Gasoline Blue Green" }, { "Metallic", 125, "Securicor Green" },
	{ "Metallic", 61, "Midnight Blue" }, { "Metallic", 62, "Dark Blue" }, { "Metallic", 63, "Saxony Blue" }, { "Metallic", 64, "Blue" },
	{ "Metallic", 65, "Mariner Blue" }, { "Metallic", 66, "Harbor Blue" }, { "Metallic", 67, "Diamond Blue" }, { "Metallic", 68, "Surf Blue" },
	{ "Metallic", 69, "Nautical Blue" }, { "Metallic", 70, "Bright Blue" }, { "Metallic", 71, "Purple Blue" }, { "Metallic", 72, "Spinnaker Blue" },
	{ "Metallic", 73, "Ultra Blue" }, { "Metallic", 146, "Very Dark Blue" }, { "Metallic", 141, "Black Blue" }, { "Metallic", 142, "Black Purple" },
	{ "Metallic", 145, "Purple" }, { "Metallic", 143, "Black Red" }, { "Metallic", 137, "Vermillion Pink" }, { "Metallic", 90, "Bronze" },
	{ "Metallic", 93, "Champagne" }, { "Metallic", 94, "Pueblo Beige" }, { "Metallic", 95, "Dark Ivory" }, { "Metallic", 96, "Choco Brown" },
	{ "Metallic", 97, "Golden Brown" }, { "Metallic", 98, "Light Brown" }, { "Metallic", 99, "Straw Beige" }, { "Metallic", 100, "Moss Brown" },
	{ "Metallic", 101, "Bison Brown" }, { "Metallic", 102, "Beechwood" }, { "Metallic", 103, "Dark Beechwood" }, { "Metallic", 104, "Choco Orange" },
	{ "Metallic", 105, "Beach Sand" }, { "Metallic", 106, "Sun Bleached Sand" }, { "Metallic", 107, "Cream" }, { "Metallic", 111, "White" },
	{ "Metallic", 112, "Frost White" },
	{ "Matte", 12, "Black" }, { "Matte", 13, "Gray" }, { "Matte", 14, "Light Gray" }, { "Matte", 131, "White" }, { "Matte", 39, "Red" },
	{ "Matte", 40, "Dark Red" }, { "Matte", 41, "Orange" }, { "Matte", 42, "Yellow" }, { "Matte", 55, "Lime Green" }, { "Matte", 128, "Green" },
	{ "Matte", 151, "Forest Green" }, { "Matte", 155, "Foliage Green" }, { "Matte", 152, "Olive Drab" }, { "Matte", 82, "Dark Blue" },
	{ "Matte", 83, "Blue" }, { "Matte", 84, "Midnight Blue" }, { "Matte", 148, "Purple" }, { "Matte", 149, "Dark Purple" },
	{ "Matte", 129, "Brown" }, { "Matte", 153, "Desert Brown" }, { "Matte", 154, "Desert Tan" },
	{ "Metals", 117, "Brushed Steel" }, { "Metals", 118, "Brushed Black Steel" }, { "Metals", 119, "Brushed Aluminum" }, { "Metals", 120, "Chrome" },
	{ "Metals", 158, "Pure Gold" }, { "Metals", 159, "Brushed Gold" },
	{ "Others", 134, "Pure White" }, { "Others", 135, "Hot Pink" }, { "Others", 136, "Salmon Pink" }, { "Others", 138, "Orange" },
	{ "Others", 139, "Green" }, { "Others", 140, "Blue" }, { "Others", 157, "Epsilon Blue" },
};
template <typename T, size_t N> static NSString *NameIn(const T (&table)[N], int index)
{
	for (const T &t : table) if (t.index == index) return @(t.name);
	return index < 0 ? @"Stock" : [NSString stringWithFormat:@"No. %d", index];
}
static NSString *PaintName(int index)
{
	for (const auto &p : kPaints) if (p.index == index) return [NSString stringWithFormat:@"%s %s", p.group, p.name];
	return [NSString stringWithFormat:@"Colour %d", index];
}
static CMRow *ModRow(NSString *title, NSString *detail, NSString *code, NSString *symbol, ItemKind kind = ITEM_COMMAND, int page = 0)
{
	CMRow *r = [CMRow new];
	r.title = title;
	r.detail = detail;
	r.code = code;
	r.symbol = symbol;
	r.kind = kind;
	r.page = page;
	return r;
}
static CMSection *ModSection(NSString *name, NSString *footer, NSArray<CMRow *> *rows)
{
	CMSection *s = [CMSection new];
	s.name = name;
	s.footer = footer;
	s.rows = rows;
	return s;
}
static NSString *PartName(const VMSlot &m, int index)
{
	return index >= 0 && index < (int)m.parts.size() ? @(m.parts[index].c_str()) : @"Stock";
}
static bool IsPerformance(int type) { return type >= 11 && type <= 16 && type != 14; }	// engine, brakes, transmission, suspension, armor
static NSArray<CMSection *> *ModsSections()
{
	const VMInfo v = VehicleMods();
	if (v.vehicle.empty())
		return @[ModSection(@"Upgrades", @"Each part of the vehicle you're in, one by one, as Los Santos Customs sells them.",
		                    @[ModRow(@"Get in a vehicle first", @"Then open the trainer again", nil, @"car")])];
	NSMutableArray<CMRow *> *performance = [NSMutableArray array], *body = [NSMutableArray array], *wheels = [NSMutableArray array],
	                        *looks = [NSMutableArray array];
	for (const VMSlot &m : v.slots)
	{
		CMRow *r = ModRow(@(m.name.c_str()), PartName(m, m.current), nil, nil, ITEM_PAGE, PAGE_MODSLOT + m.type);
		if (IsPerformance(m.type)) [performance addObject:r];
		else if (m.type == 23 || m.type == 24) [wheels addObject:r];
		else [body addObject:r];
	}
	for (const VMToggle &t : v.toggles)
	{
		CMRow *r = ModRow(@(t.name.c_str()), t.on ? @"Fitted · tap to take it off" : @"Not fitted · tap to fit it",
		                  [NSString stringWithFormat:@"vtoggle %d %d", t.type, t.on ? 0 : 1], t.on ? @"checkmark.circle.fill" : @"circle");
		if (t.type == 18) [performance addObject:r];
		else [looks addObject:r];
	}
	if (v.wheels >= 0 && !v.bike)
		[wheels insertObject:ModRow(@"Wheel Type", NameIn(kWheelTypes, v.wheels), nil, nil, ITEM_PAGE, PAGE_MODWHEELS) atIndex:0];
	if (v.paint1 >= 0)
	{
		[looks insertObject:ModRow(@"Primary Color", PaintName(v.paint1), nil, nil, ITEM_PAGE, PAGE_MODPAINT1) atIndex:0];
		[looks insertObject:ModRow(@"Secondary Color", PaintName(v.paint2), nil, nil, ITEM_PAGE, PAGE_MODPAINT2) atIndex:1];
	}
	if (!v.bike) [looks addObject:ModRow(@"Window Tint", v.tint < 0 ? @"Stock" : NameIn(kTints, v.tint), nil, nil, ITEM_PAGE, PAGE_MODTINT)];	// -1: none set
	if (v.plate >= 0) [looks addObject:ModRow(@"Plate", NameIn(kPlates, v.plate), nil, nil, ITEM_PAGE, PAGE_MODPLATE)];
	if (v.liveries > 1) [looks addObject:ModRow(@"Livery", [NSString stringWithFormat:@"No. %d of %d", v.livery + 1, v.liveries], nil, nil, ITEM_PAGE, PAGE_MODLIVERY)];
	NSMutableArray<CMSection *> *out = [NSMutableArray array];
	if (!v.preset.empty())	// 2026-11-05 (game batch 135): presets of this model, and saving this car as one
	{
		NSMutableArray<CMRow *> *presets = [NSMutableArray array];
		for (NSDictionary *p in PresetsFor(v.model))
			[presets addObject:ModRow(p[@"name"], [p[@"spawn"] boolValue] ? @"Tap for Put on and more · on every one the spawner makes"
			                                                              : @"Tap for Put on, Rename, Delete",
			                          [@"ui:preset " stringByAppendingString:p[@"id"]], [p[@"spawn"] boolValue] ? @"star.circle.fill" : @"car.side.fill")];
		[presets addObject:ModRow(@"Save this car as a preset", @"Every part, the paint, the wheels, the plate and the lights",
		                          @"ui:presetsave", @"plus.circle.fill")];
		[out addObject:ModSection(@"Presets", [NSString stringWithFormat:@"Put a saved %s back on in one tap. Mark one for the "
		                          @"spawner and every %s it makes has it.", v.vehicle.c_str(), v.vehicle.c_str()], presets)];
	}
	if (performance.count) [out addObject:ModSection(@"Performance", nil, performance)];
	if (wheels.count) [out addObject:ModSection(@"Wheels", nil, wheels)];
	if (looks.count) [out addObject:ModSection(@"Paint and lights", nil, looks)];
	if (body.count) [out addObject:ModSection(@"Body", nil, body)];
	[out addObject:ModSection(@"All at once", nil, @[
		ModRow(@"Best parts everywhere", @"The last part of every slot, turbo and xenons; wheels, horn and livery stay", @"vupgrade best", @"bolt.car.fill"),
		ModRow(@"Back to stock", @"Every part as the factory made it", @"vupgrade stock", @"arrow.uturn.backward")])];
	out[0].name = [NSString stringWithFormat:@"%s · %@", v.vehicle.c_str(), out[0].name];
	return out;
}
// A choice row: a filled circle on the one fitted (or picked)
static CMRow *ChoiceRow(NSString *title, bool current, NSString *code)
{
	return ModRow(title, current ? @"Fitted" : nil, code, current ? @"checkmark.circle.fill" : @"circle");
}
static NSArray<CMSection *> *ModChoiceSections(int page)
{
	const VMInfo v = VehicleMods();
	NSMutableArray<CMRow *> *rows = [NSMutableArray array];
	if (page >= PAGE_MODSLOT && page < PAGE_MODSLOT + 100)
	{
		for (const VMSlot &m : v.slots)
		{
			if (m.type != page - PAGE_MODSLOT) continue;
			[rows addObject:ChoiceRow(@"Stock", m.current < 0, [NSString stringWithFormat:@"vmod %d -1", m.type])];
			for (int i = 0; i < (int)m.parts.size(); i++)
				[rows addObject:ChoiceRow(@(m.parts[i].c_str()), m.current == i, [NSString stringWithFormat:@"vmod %d %d", m.type, i])];
		}
	}
	else if (page == PAGE_MODWHEELS)
	{
		for (const auto &w : kWheelTypes)	// the kinds this game has rims for (Benny's and the Tuners' come with online packs)
			if (w.index != 6 && (!v.wheelTypes || (v.wheelTypes >> w.index & 1) || v.wheels == w.index))
				[rows addObject:ChoiceRow(@(w.name), v.wheels == w.index, [NSString stringWithFormat:@"vwheels %d", w.index])];
		return @[ModSection(nil, @"A new type comes with its first rims; pick others under Wheels.", rows)];
	}
	else if (page == PAGE_MODTINT)
		for (const auto &t : kTints) [rows addObject:ChoiceRow(@(t.name), v.tint == t.index, [NSString stringWithFormat:@"vtint %d", t.index])];
	else if (page == PAGE_MODPLATE)
		for (const auto &t : kPlates) [rows addObject:ChoiceRow(@(t.name), v.plate == t.index, [NSString stringWithFormat:@"vplate %d", t.index])];
	else if (page == PAGE_MODLIVERY)
		for (int i = 0; i < v.liveries; i++)
			[rows addObject:ChoiceRow([NSString stringWithFormat:@"Livery %d", i + 1], v.livery == i, [NSString stringWithFormat:@"vlivery %d", i])];
	else if (page == PAGE_MODPAINT1 || page == PAGE_MODPAINT2)
	{
		const int which = page == PAGE_MODPAINT1 ? 1 : 2, current = which == 1 ? v.paint1 : v.paint2;
		NSMutableArray<CMSection *> *out = [NSMutableArray array];
		NSString *group = nil;
		for (const auto &p : kPaints)
		{
			if (!group || ![group isEqualToString:@(p.group)])
			{
				if (rows.count) [out addObject:ModSection(group, nil, rows)];
				rows = [NSMutableArray array];
				group = @(p.group);
			}
			[rows addObject:ChoiceRow(@(p.name), current == p.index, [NSString stringWithFormat:@"vpaint %d %d", which, p.index])];
		}
		if (rows.count) [out addObject:ModSection(group, nil, rows)];
		return out;
	}
	if (!rows.count) [rows addObject:ModRow(@"Get in a vehicle first", nil, nil, @"car")];
	return @[ModSection(nil, nil, rows)];
}

// ---------------------------------------------------------------- Clothes (2026-10-30, game batch 104)
// The user: "make it so that user can install clothes mods for singleplayer character". The character's components and
// props, each a page of what it can wear by pack: its own items first, then each DLC or mods pack's. Tapping the item
// worn shows its next design.
struct CLItem { int index, textures; std::string pack; };
struct CLSlot { bool prop; int id, current, texture; std::vector<CLItem> items; };
struct CLInfo { std::string model, name; bool online = false; std::vector<CLSlot> slots; };
static CLInfo ClothesInfo()
{
	os_unfair_lock_lock(&s_lock);
	const std::string list = s_clothes;
	const std::map<std::string, int> pending = s_clothesPending;
	os_unfair_lock_unlock(&s_lock);
	auto picked = [&](const std::string &key, int value) { auto it = pending.find(key); return it == pending.end() ? value : it->second; };
	CLInfo v;
	size_t at = 0;
	while (at < list.size())
	{
		size_t end = list.find('\n', at);
		if (end == std::string::npos) end = list.size();
		const std::vector<std::string> f = SplitTabs(list.substr(at, end - at));
		at = end + 1;
		const std::string &k = f[0];
		if (k == "ped" && f.size() >= 4) { v.model = f[1]; v.name = f[2]; v.online = f[3] == "1"; }
		else if ((k == "comp" || k == "prop") && f.size() >= 4)
		{
			const bool prop = k == "prop";
			const std::string id = f[1];
			v.slots.push_back({ prop, atoi(id.c_str()), picked((prop ? "prop " : "comp ") + id, atoi(f[2].c_str())),
			                    picked((prop ? "ptex " : "tex ") + id, atoi(f[3].c_str())), {} });
		}
		else if ((k == "item" || k == "pitem") && f.size() >= 4 && !v.slots.empty() && v.slots.back().prop == (k == "pitem"))
			v.slots.back().items.push_back({ atoi(f[2].c_str()), atoi(f[3].c_str()), f.size() >= 5 ? f[4] : "" });
	}
	return v;
}
static NSString *ClothSlotName(const CLInfo &v, const CLSlot &s)
{
	static const char *const kStory[12] = { "Head", "Beard and mask", "Hair", "Top", "Legs", "Hands", "Shoes", "Neck", "Undershirt",
	                                        "Gear", "Badges", "Jacket" };
	static const char *const kOnline[12] = { "Head", "Mask", "Hair", "Arms", "Pants", "Bag", "Shoes", "Neck", "Undershirt", "Armor",
	                                         "Decals", "Top" };
	static const char *const kProps[8] = { "Hat", "Glasses", "Earrings", "Mouth", "Left hand", "Right hand", "Watch", "Bracelet" };
	if (s.prop) return s.id >= 0 && s.id < 8 ? @(kProps[s.id]) : [NSString stringWithFormat:@"Prop %d", s.id];
	return s.id >= 0 && s.id < 12 ? @((v.online ? kOnline : kStory)[s.id]) : [NSString stringWithFormat:@"Component %d", s.id];
}
static NSString *ClothPackName(const CLInfo &v, const std::string &pack)
{
	if (pack.empty()) return v.online ? @"The game's" : [NSString stringWithFormat:@"%s's own", v.name.c_str()];
	if (!pack.compare(0, 2, "0x")) return @"A pack with no name";
	return @(pack.c_str());
}
// An item's number in its pack (from 1) and that pack's name
static NSString *ClothItemName(const CLInfo &v, const CLSlot &s, int index)
{
	if (s.prop && index < 0) return @"None";
	int n = 0;
	for (const CLItem &i : s.items)
	{
		if (i.index == index)
		{
			for (const CLItem &j : s.items) n += j.pack == i.pack && j.index <= index;
			return i.pack.empty() ? [NSString stringWithFormat:@"No. %d", n] : [NSString stringWithFormat:@"%@ · No. %d", ClothPackName(v, i.pack), n];
		}
	}
	return [NSString stringWithFormat:@"No. %d", index + 1];
}
static bool IsClothesPage(int page) { return page >= PAGE_CLOTHES && page < PAGE_CLOTHEND; }
static NSArray<CMSection *> *ClothesSections(int page)
{
	const CLInfo v = ClothesInfo();
	if (v.slots.empty())
		return @[ModSection(@"Clothes", @"The character you're playing has no clothes to change (an animal, or one made in one piece).",
		                    @[ModRow(@"Nothing to change", nil, nil, @"tshirt")])];
	if (page == PAGE_CLOTHES)
	{
		NSMutableArray<CMRow *> *clothes = [NSMutableArray array], *props = [NSMutableArray array];
		for (const CLSlot &s : v.slots)
		{
			const CLItem *worn = nullptr;
			for (const CLItem &i : s.items) if (i.index == s.current) worn = &i;
			if (!s.prop && s.items.size() < 2 && (!worn || worn->textures < 2)) continue;	// nothing else to wear there
			NSString *detail = ClothItemName(v, s, s.current);
			if (worn && worn->textures > 1) detail = [detail stringByAppendingFormat:@" · design %d of %d", s.texture + 1, worn->textures];
			[(s.prop ? props : clothes) addObject:ModRow(ClothSlotName(v, s), detail, nil, nil, ITEM_PAGE,
			                                             (s.prop ? PAGE_CLOTHPROP : PAGE_CLOTHSLOT) + s.id)];
		}
		int mods = 0;
		std::vector<std::string> packs;
		for (const CLSlot &s : v.slots)
			for (const CLItem &i : s.items)
				if (!i.pack.empty() && std::find(packs.begin(), packs.end(), i.pack) == packs.end()) packs.push_back(i.pack), mods++;
		NSString *footer = compat_OnlineFreemode() ? @"Worn at once. GTA Online itself keeps what its stores and wardrobes last gave you."	// game batch 161
		                   : v.online ? @"Your Online character's clothes are kept by Edit your character (the GTA Online page); picks made here last until you leave."
		                            : @"The game keeps these as it keeps a shop's. Clothes mods: IMPORT MOD in the launcher's MODS tab; an add-on pack's items show under its name, a replacement is the item it replaces.";
		NSMutableArray<CMSection *> *out = [NSMutableArray array];
		if (compat_OnlineFreemode())	// game batch 161: the dressing room on the Del Perro pier: turning the character
			[out addObject:ModSection(@"Dressing room", @"You stand on the Del Perro pier while these pages are open, and go back where you were after.",
			                          @[ModRow(@"Turn left", nil, @"online dress turn 45", @"arrow.counterclockwise"),
			                            ModRow(@"Turn right", nil, @"online dress turn -45", @"arrow.clockwise"),
			                            ModRow(@"Turn around", @"Your back to the camera, or your front again", @"online dress turn 180", @"arrow.uturn.backward")])];
		if (clothes.count) [out addObject:ModSection(@(v.name.c_str()), props.count ? nil : footer, clothes)];
		if (props.count) [out addObject:ModSection(@"Accessories", footer, props)];
		if (mods) out.firstObject.name = [NSString stringWithFormat:@"%s · %d pack%@ of clothes", v.name.c_str(), mods, mods == 1 ? @"" : @"s"];
		return out;
	}
	const bool prop = page >= PAGE_CLOTHPROP;
	const int id = page - (prop ? PAGE_CLOTHPROP : PAGE_CLOTHSLOT);
	NSMutableArray<CMSection *> *out = [NSMutableArray array];
	for (const CLSlot &s : v.slots)
	{
		if (s.prop != prop || s.id != id) continue;
		NSMutableArray<CMRow *> *rows = [NSMutableArray array];
		std::string pack = "\x01";
		int n = 0;
		if (prop) [rows addObject:ChoiceRow(@"None", s.current < 0, [NSString stringWithFormat:@"wearprop %d -1 0", s.id])];
		for (const CLItem &i : s.items)
		{
			if (i.pack != pack)
			{
				if (rows.count) [out addObject:ModSection(out.count || pack != "\x01" ? ClothPackName(v, pack) : nil, nil, rows)];
				rows = [NSMutableArray array];
				pack = i.pack;
				n = 0;
			}
			n++;
			const bool worn = s.current == i.index;
			NSString *code = [NSString stringWithFormat:@"%@ %d %d %d", prop ? @"wearprop" : @"wear", s.id, i.index,
			                  worn && i.textures > 1 ? (s.texture + 1) % i.textures : 0];
			CMRow *r = ChoiceRow([NSString stringWithFormat:@"No. %d", n], worn, code);
			if (worn) r.detail = i.textures > 1 ? [NSString stringWithFormat:@"Worn · design %d of %d · tap for the next", s.texture + 1, i.textures] : @"Worn";
			else if (i.textures > 1) r.detail = [NSString stringWithFormat:@"%d designs", i.textures];
			[rows addObject:r];
		}
		if (rows.count) [out addObject:ModSection(ClothPackName(v, pack), nil, rows)];
	}
	if (out.count) out.lastObject.footer = @"Picks show when you go back to the game.";
	return out.count ? out : @[ModSection(nil, nil, @[ModRow(@"Not there any more", @"The character changed", nil, @"tshirt")])];
}
static NSString *ClothesTitle(int page)
{
	if (page == PAGE_CLOTHES) return @"Clothes";
	const CLInfo v = ClothesInfo();
	const bool prop = page >= PAGE_CLOTHPROP;
	const int id = page - (prop ? PAGE_CLOTHPROP : PAGE_CLOTHSLOT);
	for (const CLSlot &s : v.slots) if (s.prop == prop && s.id == id) return ClothSlotName(v, s);
	return @"Clothes";
}

// ---------------------------------------------------------------- Attachments (2026-10-30, game batch 105)
// Testers: "the generated weapons don't have any attachments". The weapon in the player's hands: each attach point a
// page of its parts (the game's names: Extended Clip, Suppressor...), and its tints.
struct WAPart { unsigned hash; std::string name; bool on, standard; };
struct WAPoint { std::string name; std::vector<WAPart> parts; };
struct WAInfo { unsigned hash = 0; std::string name; int tint = 0, tints = 0; std::vector<WAPoint> points; };
static WAInfo WeaponInHand()
{
	os_unfair_lock_lock(&s_lock);
	const std::string list = s_weapon;
	const std::map<std::string, int> pending = s_weaponPending;
	os_unfair_lock_unlock(&s_lock);
	auto picked = [&](const std::string &key, int value) { auto it = pending.find(key); return it == pending.end() ? value : it->second; };
	WAInfo v;
	size_t at = 0;
	while (at < list.size())
	{
		size_t end = list.find('\n', at);
		if (end == std::string::npos) end = list.size();
		const std::vector<std::string> f = SplitTabs(list.substr(at, end - at));
		at = end + 1;
		const std::string &k = f[0];
		if (k == "weapon" && f.size() >= 5)
		{
			v.hash = (unsigned)strtoul(f[1].c_str(), NULL, 10);
			v.name = f[2];
			v.tint = picked("tint", atoi(f[3].c_str()));
			v.tints = atoi(f[4].c_str());
		}
		else if (k == "point" && f.size() >= 2) v.points.push_back({ f[1], {} });
		else if (k == "comp" && f.size() >= 5 && !v.points.empty())
			v.points.back().parts.push_back({ (unsigned)strtoul(f[1].c_str(), NULL, 10), f[2], picked("comp " + f[1], atoi(f[3].c_str())) != 0, f[4] == "1" });
	}
	return v;
}
// A pick on an Attachments page ("wcomp <weapon> <part> <0|1>", "wtint <weapon> <tint>"): shown at once, the other parts
// of its attach point off (one part a point)
static bool ArmouryPicked(const char *code)
{
	unsigned weapon = 0, part = 0;
	int on = 0;
	char verb[16] = "";
	if (sscanf(code, "%15s %u %u %d", verb, &weapon, &part, &on) == 4 && !strcmp(verb, "wcomp"))
	{
		const WAInfo v = WeaponInHand();
		os_unfair_lock_lock(&s_lock);
		for (const WAPoint &p : v.points)
			for (const WAPart &a : p.parts)
				if (a.hash == part)
					for (const WAPart &b : p.parts) s_weaponPending["comp " + std::to_string(b.hash)] = b.hash == part ? on : 0;
		os_unfair_lock_unlock(&s_lock);
		return true;
	}
	if (sscanf(code, "%15s %u %u", verb, &weapon, &part) == 3 && !strcmp(verb, "wtint"))
	{
		os_unfair_lock_lock(&s_lock);
		s_weaponPending["tint"] = (int)part;
		os_unfair_lock_unlock(&s_lock);
		return true;
	}
	return false;
}
// The tints' names as the gun shops sell them: the 8 of most weapons, the Mk II weapons' 32
static const char *const kWeaponTints[8] = { "Black", "Green", "Gold", "Pink", "Army", "LSPD", "Orange", "Platinum" };
static const char *const kWeaponTintsMk2[32] = {
	"Classic Black", "Classic Gray", "Classic Two-Tone", "Classic White", "Classic Beige", "Classic Green", "Classic Blue",
	"Classic Earth", "Classic Brown & Black", "Red Contrast", "Blue Contrast", "Yellow Contrast", "Orange Contrast", "Bold Pink",
	"Bold Purple & Yellow", "Bold Orange", "Bold Green & Purple", "Bold Red Features", "Bold Green Features", "Bold Cyan Features",
	"Bold Yellow Features", "Bold Red & White", "Bold Blue & White", "Metallic Gold", "Metallic Platinum", "Metallic Gray & Lilac",
	"Metallic Purple & Lime", "Metallic Red", "Metallic Green", "Metallic Blue", "Metallic White & Aqua", "Metallic Red & Yellow" };
static NSString *WeaponTintName(const WAInfo &v, int tint)
{
	if (v.tints == 8 && tint >= 0 && tint < 8) return @(kWeaponTints[tint]);
	if (v.tints == 32 && tint >= 0 && tint < 32) return @(kWeaponTintsMk2[tint]);
	return [NSString stringWithFormat:@"Tint %d", tint + 1];
}
static bool IsArmouryPage(int page) { return page >= PAGE_ARMOURY && page < PAGE_ARMOURYEND; }
static NSArray<CMSection *> *ArmourySections(int page)
{
	const WAInfo v = WeaponInHand();
	if (!v.hash)
		return @[ModSection(@"Attachments and tint", @"Pick a weapon in the weapon wheel, then open the trainer again.",
		                    @[ModRow(@"No weapon in your hands", nil, nil, @"hand.raised")])];
	if (page == PAGE_ARMOURY)
	{
		NSMutableArray<CMRow *> *rows = [NSMutableArray array];
		for (size_t i = 0; i < v.points.size() && i < PAGE_ARMOURYEND - PAGE_ARMOURYPOINT; i++)
		{
			const WAPoint &p = v.points[i];
			NSString *on = nil;
			for (const WAPart &a : p.parts) if (a.on) on = @(a.name.c_str());
			[rows addObject:ModRow(@(p.name.c_str()), on ?: @"None", nil, nil, ITEM_PAGE, PAGE_ARMOURYPOINT + (int)i)];
		}
		if (v.tints > 1) [rows addObject:ModRow(@"Tint", WeaponTintName(v, v.tint), nil, nil, ITEM_PAGE, PAGE_ARMOURYTINT)];
		if (!rows.count) [rows addObject:ModRow(@"Nothing to fit", @"This weapon takes no attachments", nil, @"info.circle")];
		NSMutableArray<CMSection *> *out = [NSMutableArray arrayWithObject:ModSection(@(v.name.c_str()), nil, rows)];
		if (!v.points.empty())
			[out addObject:ModSection(@"All at once", @"Picks show when you go back to the game; the weapon keeps them, through skin changes too.", @[
				ModRow(@"Best attachments", @"Largest magazine, scope, suppressor, flashlight, grip", [NSString stringWithFormat:@"wbest %u", v.hash], @"bolt.fill"),
				ModRow(@"Back to stock", @"As the gun shop sells it", [NSString stringWithFormat:@"wstock %u", v.hash], @"arrow.uturn.backward")])];
		return out;
	}
	NSMutableArray<CMRow *> *rows = [NSMutableArray array];
	if (page == PAGE_ARMOURYTINT)
	{
		for (int t = 0; t < v.tints; t++)
			[rows addObject:ChoiceRow(WeaponTintName(v, t), v.tint == t, [NSString stringWithFormat:@"wtint %u %d", v.hash, t])];
		return @[ModSection(@(v.name.c_str()), @"Picks show when you go back to the game.", rows)];
	}
	const size_t i = (size_t)(page - PAGE_ARMOURYPOINT);
	if (i >= v.points.size())
		return @[ModSection(nil, nil, @[ModRow(@"Not there any more", @"The weapon in your hands changed", nil, @"hand.raised")])];
	const WAPoint &p = v.points[i];
	bool standard = false;
	unsigned on = 0;
	for (const WAPart &a : p.parts) { standard |= a.standard; if (a.on) on = a.hash; }
	if (!standard)	// a part of its own can come off; a magazine is swapped for another
		[rows addObject:ChoiceRow(@"None", !on, on ? [NSString stringWithFormat:@"wcomp %u %u 0", v.hash, on] : nil)];
	for (const WAPart &a : p.parts)
		[rows addObject:ChoiceRow(@(a.name.c_str()), a.on, [NSString stringWithFormat:@"wcomp %u %u 1", v.hash, a.hash])];
	return @[ModSection(@(v.name.c_str()), @"Picks show when you go back to the game.", rows)];
}
static NSString *ArmouryTitle(int page)
{
	if (page == PAGE_ARMOURY) return @"Attachments and tint";
	if (page == PAGE_ARMOURYTINT) return @"Tint";
	const WAInfo v = WeaponInHand();
	const size_t i = (size_t)(page - PAGE_ARMOURYPOINT);
	return i < v.points.size() ? @(v.points[i].name.c_str()) : @"Attachments";
}

// ---------------------------------------------------------------- your places (2026-11-13, game batch 153)
// A supporter's wishlist: "one-tap waypoint teleport + saved spawn points for custom maps". Teleport › Your places: Save
// where you are (the game sends the spot and a name from its street and area: compat_TrainerSavePlace), each saved one a
// tap away ("goto x y z heading"), renamed or deleted. Documents/Rockstar Games/GTA V/trainer_places.json, any map.
static NSString *PlacesPath(void)
{
	return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/Rockstar Games/GTA V/trainer_places.json"];
}
static NSMutableArray<NSMutableDictionary *> *LoadPlaces(void)
{
	NSMutableArray<NSMutableDictionary *> *out = [NSMutableArray array];
	NSData *d = [NSData dataWithContentsOfFile:PlacesPath()];
	id j = d ? [NSJSONSerialization JSONObjectWithData:d options:NSJSONReadingMutableContainers error:nil] : nil;
	NSArray *list = [j isKindOfClass:NSDictionary.class] ? j[@"places"] : nil;
	for (id p in [list isKindOfClass:NSArray.class] ? list : @[])
		if ([p isKindOfClass:NSMutableDictionary.class] && [p[@"id"] isKindOfClass:NSString.class] && [p[@"name"] isKindOfClass:NSString.class] &&
		    [p[@"x"] isKindOfClass:NSNumber.class] && [p[@"y"] isKindOfClass:NSNumber.class] && [p[@"z"] isKindOfClass:NSNumber.class])
			[out addObject:p];
	return out;
}
static void SavePlaces(NSArray<NSDictionary *> *all)
{
	[NSFileManager.defaultManager createDirectoryAtPath:PlacesPath().stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
	[[NSJSONSerialization dataWithJSONObject:@{ @"places": all } options:NSJSONWritingPrettyPrinted error:nil] writeToFile:PlacesPath() atomically:YES];
}
static NSMutableDictionary *PlaceWithId(NSString *ident)
{
	for (NSMutableDictionary *p in LoadPlaces()) if ([p[@"id"] isEqualToString:ident]) return p;
	return nil;
}
static void PlaceChange(NSString *ident, NSString *newName)	// nil: deleted
{
	NSMutableArray<NSMutableDictionary *> *all = LoadPlaces();
	for (NSUInteger i = 0; i < all.count; i++)
		if ([all[i][@"id"] isEqualToString:ident])
		{
			if (newName) all[i][@"name"] = newName;
			else [all removeObjectAtIndex:i];
			break;
		}
	SavePlaces(all);
}
static void PlaceGo(NSDictionary *p)
{
	char command[128];
	snprintf(command, sizeof command, "goto %.2f %.2f %.2f %.1f", [p[@"x"] doubleValue], [p[@"y"] doubleValue], [p[@"z"] doubleValue],
	         [p[@"heading"] isKindOfClass:NSNumber.class] ? [p[@"heading"] doubleValue] : 1000.0);
	os_unfair_lock_lock(&s_lock);
	s_commands.push_back(command);
	os_unfair_lock_unlock(&s_lock);
}
// From the game ("place save"): the spot, kept at once (on the main thread, as the pages read the file)
extern "C" __attribute__((visibility("default"))) void compat_TrainerSavePlace(const char *name, float x, float y, float z, float heading)
{
	NSString *n = name && name[0] ? [NSString stringWithUTF8String:name] : nil;
	if (!n.length) n = @"A place";
	dispatch_async(dispatch_get_main_queue(), ^{
		NSMutableArray<NSMutableDictionary *> *all = LoadPlaces();
		[all addObject:[@{ @"id": NSUUID.UUID.UUIDString, @"name": n, @"x": @(x), @"y": @(y), @"z": @(z), @"heading": @(heading),
		                   @"saved": @((long long)NSDate.date.timeIntervalSince1970) } mutableCopy]];
		SavePlaces(all);
	});
}
static CMSection *PlacesSection()
{
	NSMutableArray<CMRow *> *rows = [NSMutableArray array];
	CMRow *save = [CMRow new];
	save.title = @"Save where you are";
	save.detail = @"A place to come back to, on any map";
	save.code = @"place save";
	save.kind = ITEM_COMMAND;
	save.symbol = @"plus.circle.fill";
	[rows addObject:save];
	for (NSDictionary *p in LoadPlaces())
	{
		CMRow *r = [CMRow new];
		r.title = p[@"name"];
		r.detail = @"Tap to go there, rename or delete it";
		r.code = [@"ui:place " stringByAppendingString:p[@"id"]];
		r.kind = ITEM_COMMAND;
		r.symbol = @"mappin.circle.fill";
		[rows addObject:r];
	}
	CMSection *s = [CMSection new];
	s.name = @"Your places";
	s.footer = @"Kept on this device. A vehicle you're in comes along.";
	s.rows = rows;
	return s;
}

// 2026-11-13 (game batch 153, a supporter's wishlist: "load user-installed add-on/replace skin mods as bodyguards"): the
// mods folder's characters as bodyguards ("guard model <name>"), and any character by its model name (a replaced one)
static CMSection *GuardModSection()
{
	NSMutableArray<CMRow *> *rows = [NSMutableArray array];
	for (CMRow *a in AddonPedSection().rows)
	{
		CMRow *r = [CMRow new];
		r.title = a.title;
		r.detail = a.detail;
		r.code = [@"guard model " stringByAppendingString:a.title];
		r.kind = ITEM_COMMAND;
		r.find = a.find;	// batch 157: searchable by pack, "dlc" or "mod" too
		[rows addObject:r];
	}
	CMRow *any = [CMRow new];
	any.title = @"Any character by its model name";
	any.detail = @"One a mod replaced, or any the Skins page lists";
	any.code = @"ui:guardmodel";
	any.kind = ITEM_COMMAND;
	any.symbol = @"keyboard";
	[rows addObject:any];
	CMSection *s = [CMSection new];
	s.name = @"From your mods";
	s.footer = @"Add-on characters from the mods folder (the launcher's MODS tab), or a character a mod replaced. They carry a pistol (Their weapon changes it).";
	s.rows = rows;
	return s;
}
// batch 157: Rockstar's DLC characters and the player's own mods apart; "Any character by its model name" ends the second
static NSArray<CMSection *> *GuardModSections()
{
	CMSection *all = GuardModSection();
	CMRow *any = all.rows.lastObject;
	CMSection *listed = [CMSection new];
	listed.rows = [all.rows subarrayWithRange:NSMakeRange(0, all.rows.count - 1)];
	NSMutableArray<CMSection *> *out = [SplitAddons(listed, @"From GTA Online DLC", @"Rockstar's GTA Online packs in the mods folder. Swipe a row to star it.",
	                                               @"From your mods", all.footer) mutableCopy];
	if (out.count && [out.lastObject.name isEqualToString:@"From your mods"])
		out.lastObject.rows = [out.lastObject.rows arrayByAddingObject:any];
	else
	{
		CMSection *mods = [CMSection new];
		mods.name = @"From your mods";
		mods.footer = all.footer;
		mods.rows = @[any];
		[out addObject:mods];
	}
	return out;
}

// ---- batch 157: the Active squad and each bodyguard's own page (the tester's mock-up: dismiss, duplicate, warp, weapons,
// god mode, stance one by one). The game's list (s_guards) is a line each: id, name, model, health, god, stance, weapon, where.
enum { PAGE_SQUAD = 20000 };	// + the bodyguard's id (past the Jobs pages' numbers, before kAddonPage)
static bool IsSquadPage(int page) { return page > PAGE_SQUAD && page < PAGE_SQUAD + 70000; }
struct GuardLine { int id = 0, health = 0, stance = 0; bool god = false; std::string name, model, weapon, where; };
static std::vector<GuardLine> GuardLines()
{
	std::vector<GuardLine> out;
	const std::string text = GuardsText();
	size_t at = 0;
	while (at < text.size())
	{
		size_t end = text.find('\n', at);
		if (end == std::string::npos) end = text.size();
		std::vector<std::string> f;
		size_t from = at;
		for (;;)
		{
			const size_t tab = text.find('\t', from);
			if (tab == std::string::npos || tab > end) { f.push_back(text.substr(from, end - from)); break; }
			f.push_back(text.substr(from, tab - from));
			from = tab + 1;
		}
		if (f.size() >= 8)
		{
			GuardLine g;
			g.id = atoi(f[0].c_str());
			g.name = f[1];
			g.model = f[2];
			g.health = atoi(f[3].c_str());
			g.god = f[4] == "1";
			g.stance = atoi(f[5].c_str());
			g.weapon = f[6];
			g.where = f[7];
			if (g.id > 0) out.push_back(g);
		}
		at = end + 1;
	}
	return out;
}
static NSString *StanceTitle(int stance) { return stance == 1 ? @"Aggressive" : stance == 2 ? @"Passive" : @"Defensive"; }
static NSString *WhereTitle(const std::string &w)
{
	return w == "car" ? @"in your vehicle" : w == "escort" ? @"in the escort car" : w == "vehicle" ? @"in a vehicle" :
	       w == "hold" ? @"holding a position" : w == "patrol" ? @"patrolling" : @"on foot";
}
static const struct { const char *key, *title; } kGuardWeapons[] = {
	{ "WEAPON_PISTOL", "Pistol" }, { "WEAPON_SMG", "SMG" }, { "WEAPON_CARBINERIFLE", "Carbine rifle" },
	{ "WEAPON_PUMPSHOTGUN", "Pump shotgun" }, { "WEAPON_COMBATMG", "Combat MG" }, { "WEAPON_SNIPERRIFLE", "Sniper rifle" },
	{ "WEAPON_RPG", "RPG" }, { "WEAPON_KNIFE", "Knife" },
};
static NSString *GuardWeaponTitle(const std::string &key)
{
	for (const auto &w : kGuardWeapons) if (key == w.key) return @(w.title);
	return key.empty() ? nil : @(key.c_str());
}
static CMSection *ActiveSquadSection()
{
	NSMutableArray<CMRow *> *rows = [NSMutableArray array];
	for (const GuardLine &g : GuardLines())
	{
		CMRow *r = [CMRow new];
		r.title = [NSString stringWithFormat:@"%s%@", g.name.c_str(), g.god ? @" · invincible" : @""];
		NSString *weapon = GuardWeaponTitle(g.weapon);
		r.detail = [NSString stringWithFormat:@"%d%% · %@ · %@%@", g.health, StanceTitle(g.stance), WhereTitle(g.where),
		            weapon ? [@" · " stringByAppendingString:weapon] : @""];
		r.kind = ITEM_PAGE;
		r.page = PAGE_SQUAD + g.id;
		r.symbol = g.health > 0 ? @"person.fill.checkmark" : @"person.fill.xmark";
		r.find = [NSString stringWithFormat:@"%s %s squad", g.name.c_str(), g.model.c_str()];
		[rows addObject:r];
	}
	CMSection *s = [CMSection new];
	s.name = @"Active squad";
	s.footer = rows.count ? @"Tap one for their own orders. Defensive fights back, Aggressive goes after every enemy around, Passive never fights."
	                      : @"Nobody yet: hire someone below. Each one you hire shows here, to bring over, dismiss, copy or give their own stance, weapon and god mode.";
	s.rows = rows;
	return s;
}
static CMRow *SquadRow(NSString *title, NSString *detail, NSString *code, NSString *symbol)
{
	CMRow *r = [CMRow new];
	r.title = title;
	r.detail = detail;
	r.code = code;
	r.kind = ITEM_COMMAND;
	r.symbol = symbol;
	return r;
}
static NSString *SquadTitle(int page)
{
	for (const GuardLine &g : GuardLines()) if (g.id == page - PAGE_SQUAD) return @(g.name.c_str());
	return @"Bodyguard";
}
// A squad pick shows at once (the game does it when it runs again, and its next list says the same); true if it was one
static bool SquadPicked(NSString *code, bool *dismissed)
{
	*dismissed = false;
	if (![code hasPrefix:@"squad "]) return false;
	int id = 0;
	char what[16] = "", arg[40] = "";
	if (sscanf(code.UTF8String, "squad %d %15s %39s", &id, what, arg) < 2) return false;
	std::string text;
	bool any = false;
	for (GuardLine g : GuardLines())
	{
		if (g.id == id)
		{
			any = true;
			if (!strcmp(what, "dismiss")) { *dismissed = true; continue; }
			if (!strcmp(what, "stance")) g.stance = !strcmp(arg, "aggressive") ? 1 : !strcmp(arg, "passive") ? 2 : 0;
			else if (!strcmp(what, "god")) g.god = atoi(arg) != 0;
			else if (!strcmp(what, "weapon")) g.weapon = strcmp(arg, "default") ? arg : "";
		}
		char line[512];
		snprintf(line, sizeof(line), "%d\t%s\t%s\t%d\t%d\t%d\t%s\t%s\n", g.id, g.name.c_str(), g.model.c_str(), g.health, g.god ? 1 : 0, g.stance,
		         g.weapon.c_str(), g.where.c_str());
		text += line;
	}
	if (any) compat_SetTrainerGuards(text.c_str());
	return any && strcmp(what, "warp") && strcmp(what, "copy") && strcmp(what, "emote");
}
static NSArray<CMSection *> *SquadSections(int page)
{
	const int id = page - PAGE_SQUAD;
	const GuardLine *found = NULL;
	const std::vector<GuardLine> lines = GuardLines();
	for (const GuardLine &g : lines) if (g.id == id) found = &g;
	CMSection *gone = [CMSection new];
	if (!found)
	{
		gone.name = @"Not with you any more";
		gone.footer = @"Dismissed, or they didn't make it.";
		gone.rows = @[];
		return @[gone];
	}
	NSString *(^cmd)(NSString *) = ^NSString *(NSString *what) { return [NSString stringWithFormat:@"squad %d %@", id, what]; };
	CMSection *now = [CMSection new];
	now.name = [NSString stringWithFormat:@"%s · %d%% · %@", found->name.c_str(), found->health, WhereTitle(found->where)];
	now.rows = @[SquadRow(@"Bring them here", @"Into your vehicle if there's a seat, else beside you", cmd(@"warp"), @"location.fill"),
	             SquadRow(@"Hire one more like this", @"The same character, stance, weapon and god mode", cmd(@"copy"), @"plus.square.on.square"),
	             SquadRow(@"Dismiss", @"They walk off and are gone", cmd(@"dismiss"), @"person.fill.xmark")];
	CMSection *stance = [CMSection new];
	stance.name = @"Stance";
	NSMutableArray<CMRow *> *stances = [NSMutableArray array];
	NSArray<NSArray<NSString *> *> *kinds = @[@[@"Defensive", @"Fights whoever fights you or them", @"defensive"],
	                                          @[@"Aggressive", @"Goes after every enemy around, from further", @"aggressive"],
	                                          @[@"Passive", @"Never fights: only follows", @"passive"]];
	for (NSUInteger i = 0; i < kinds.count; i++)
		[stances addObject:SquadRow(kinds[i][0], kinds[i][1], cmd([@"stance " stringByAppendingString:kinds[i][2]]),
		                            (int)i == found->stance ? @"checkmark.circle.fill" : @"circle")];
	stance.rows = stances;
	CMSection *god = [CMSection new];
	god.name = @"God mode";
	god.footer = @"Bodyguards › Invincible bodyguards covers them all.";
	god.rows = @[SquadRow(@"Invincible", nil, cmd(@"god 1"), found->god ? @"checkmark.circle.fill" : @"circle"),
	             SquadRow(@"Can be hurt", nil, cmd(@"god 0"), found->god ? @"circle" : @"checkmark.circle.fill")];
	CMSection *weapon = [CMSection new];
	weapon.name = @"Their weapon";
	NSMutableArray<CMRow *> *weapons = [NSMutableArray arrayWithObject:SquadRow(@"Their own", @"Their kind's, or the page's choice for all",
		cmd(@"weapon default"), found->weapon.empty() ? @"checkmark.circle.fill" : @"circle")];
	for (const auto &w : kGuardWeapons)
		[weapons addObject:SquadRow(@(w.title), nil, cmd([@"weapon " stringByAppendingString:@(w.key)]), found->weapon == w.key ? @"checkmark.circle.fill" : @"circle")];
	weapon.rows = weapons;
	CMSection *with = [CMSection new];
	with.name = @"With you";
	with.footer = @"Both on foot, within 30 m.";
	NSArray<NSArray<NSString *> *> *emotes = @[@[@"Hug", @"hug"], @[@"Kiss", @"kiss"], @[@"Handshake", @"handshake"], @[@"High five", @"highfive"],
	                                           @[@"Bro hug", @"brohug"], @[@"Fist bump", @"fistbump"], @[@"Backslap", @"backslap"], @[@"Manly handshake", @"manlyhandshake"]];
	NSMutableArray<CMRow *> *emoteRows = [NSMutableArray array];
	for (NSArray<NSString *> *e in emotes) [emoteRows addObject:SquadRow(e[0], nil, cmd([@"emote " stringByAppendingString:e[1]]), nil)];
	with.rows = emoteRows;
	return @[now, stance, god, weapon, with];
}
// What was typed for "Any character by its model name": the hire, or why not
static NSString *GuardModelTyped(NSString *typed)
{
	NSString *model = [[typed stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
	if (!model.length) return nil;
	if (model.length > 31 || [model rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet].location != NSNotFound)
		return @"A model name is one word, like a_f_y_beach_01";
	os_unfair_lock_lock(&s_lock);
	s_commands.push_back(std::string("guard model ") + model.UTF8String);
	os_unfair_lock_unlock(&s_lock);
	return [NSString stringWithFormat:@"%@: hired as you go back to the game", model];
}

// What a page is called (the game's lists' pages past PAGE_COUNT have names of their own)
static NSString *JobsTitle(int page);	// below
static NSString *PageTitle(int page)
{
	if (IsSquadPage(page)) return SquadTitle(page);	// batch 157
	if (page >= 0 && page < PAGE_COUNT) return @(kPages[page].title);
	if (IsClothesPage(page)) return ClothesTitle(page);
	if (IsArmouryPage(page)) return ArmouryTitle(page);
	if (page == PAGE_OUTFITS) return @"Outfits";	// 2026-11-02 (game batch 121)
	if (page == PAGE_NAMECOLOUR) return @"Name colour";
	if (page == PAGE_WEAPONRULES) return @"Weapons allowed";	// batch 153
	if (page >= PAGE_MODSLOT && page < PAGE_MODSLOT + 100)
	{
		for (const VMSlot &m : VehicleMods().slots) if (m.type == page - PAGE_MODSLOT) return @(m.name.c_str());
		return @"Upgrades";
	}
	switch (page)
	{
	case PAGE_MODWHEELS: return @"Wheel Type";
	case PAGE_MODTINT: return @"Window Tint";
	case PAGE_MODPLATE: return @"Plate";
	case PAGE_MODPAINT1: return @"Primary Color";
	case PAGE_MODPAINT2: return @"Secondary Color";
	case PAGE_MODLIVERY: return @"Livery";
	default: return JobsTitle(page);
	}
}
static bool IsModsPage(int page) { return page == PAGE_MODS || (page >= PAGE_MODSLOT && page < PAGE_JOBLIST); }

// ---------------------------------------------------------------- Jobs (2026-10-29, game batch 101)
// The user: "lets implement the races, deathmatches, survivals and contact missions for now". The 2014 job library's
// (jobs_catalogue.h) by kind and section; a job starts with "online job <kind> <id> <opponents> <laps>" (macport_jobs.cpp
// runs it). Opponents (AI racers, deathmatch bots) and laps are this page's own settings.
#include "jobs_catalogue.h"
std::string online_job_status();	// jobs.mm
static const char *const kJobKinds[] = { "Races", "Deathmatches", "Survivals", "Contact Missions", "Heists" };	// 2026-10-31: heists (game batch 107)
static const char *const kJobSymbols[] = { "flag.checkered", "scope", "shield.lefthalf.filled", "person.wave.2", "banknote.fill" };
static int s_jobOpponents = 5, s_jobLaps = 3;
static NSString *JobsTitle(int page)
{
	const int kind = page - PAGE_JOBLIST;
	return kind >= 0 && kind < 5 ? @(kJobKinds[kind]) : @"Jobs";
}
static NSString *JobPlayers(const JobEntry &j)
{
	return j.minPlayers == j.maxPlayers ? [NSString stringWithFormat:@"%d players", j.maxPlayers]
	                                    : [NSString stringWithFormat:@"%d–%d players", j.minPlayers, j.maxPlayers];
}
static NSArray<CMSection *> *JobsSections(int page)
{
	if (compat_OnlineMode() == 0)
		return @[ModSection(@"Jobs", @"GTA Online's jobs run in the GTA Online sandbox: Exit Game, then pick GTA Online in the launcher.",
		                    @[ModRow(@"This is story mode", nil, nil, @"info.circle")])];
	const std::string status = online_job_status();
	NSMutableArray<CMSection *> *out = [NSMutableArray array];
	std::string state;
	bool host = false;
	online_session_parse(&state, &host, nullptr);
	// batch 157 (the user: "make the jobs as invite jobs in a server, something like gta online has"): any player's job in a
	// session is an invite (game macport_jobs.cpp); a guest's no longer runs on its own device only (2026-10-30's rule)
	const bool inSession = state == "session";	// 2026-10-31 (game batch 108): the one who started it cancels it for everyone
	CMRow *cancel = ModRow(@"Cancel the job", inSession ? @"Everyone in it goes back to free roam (or, still inviting, the invite is called off)" : @"Back to free roam where you were", @"online job quit", @"xmark.octagon.fill");
	if (page == PAGE_JOBS)
	{
		if (!status.empty())
			[out addObject:ModSection(@"Now playing", nil, @[ModRow(@(status.c_str()), @"The job under way", nil, @"play.circle.fill"), cancel])];
		if (inSession)	// batch 157
			[out addObject:ModSection(@"Invites", @"A job you pick here invites the session's players: they join with E or the Use button within 20 s, and it starts with those who joined.", @[
				ModRow(@"Join the job you're invited to", @"The latest invite (E or the Use button does the same while its prompt is up)", @"online job accept", @"envelope.open.fill"),
				ModRow(@"Start my invite now", @"Don't wait the 20 s: it starts with the players who joined so far", @"online job startnow", @"play.fill"),
				ModRow(@"Call off my invite", nil, @"online job quit", @"xmark.circle")])];
		NSMutableArray<CMRow *> *kinds = [NSMutableArray array];
		for (int k = 0; k < 4; k++)
		{
			int n = 0;
			for (const JobEntry &j : kJobs) n += j.kind == k;
			[kinds addObject:ModRow(@(kJobKinds[k]), [NSString stringWithFormat:@"%d jobs", n], nil, @(kJobSymbols[k]), ITEM_PAGE, PAGE_JOBLIST + k)];
		}
		[out addObject:ModSection(@"GTA Online's jobs", @"Rockstar's jobs from 2014 that the game's files keep. In a session a job is an invite: the players who join play it together (their own place on the grid; the racers, bots and enemies of the one who started it).", kinds)];
		// 2026-10-31 (the user: "heist mission script for custom heist missions in online"): game batch 107, heists.mm
		[out addObject:ModSection(@"Heists", @"The port's own, at places of the story's heists, and your own heist files. The take is shared out among the crew.",
		                          @[ModRow(@"Heists", [NSString stringWithFormat:@"%lu heists", (unsigned long)heist_list().size()], nil, @"banknote.fill", ITEM_PAGE, PAGE_JOBLIST + 4)])];
		[out addObject:ModSection(@"Settings", nil, @[
			ModRow(@"Opponents", [NSString stringWithFormat:@"%d · AI racers in races, bots in deathmatches · tap to change", s_jobOpponents], @"ui:jobopponents", @"person.3.fill"),
			ModRow(@"Laps", [NSString stringWithFormat:@"%d · for lap races · tap to change", s_jobLaps], @"ui:joblaps", @"arrow.triangle.2.circlepath")])];
		return out;
	}
	const int kind = page - PAGE_JOBLIST;
	if (kind == 4)	// 2026-10-31: the heists (game batch 107; compat heists.mm reads them)
	{
		NSMutableArray<CMRow *> *builtIn = [NSMutableArray array], *own = [NSMutableArray array];
		for (const HeistInfo &h : heist_list())
		{
			CMRow *r = ModRow(@(h.name.c_str()), [NSString stringWithFormat:@"%s · %d steps", h.description.c_str(), h.steps],
			                  [NSString stringWithFormat:@"online job 4 %s 0 0", h.id.c_str()], nil);
			r.find = [NSString stringWithFormat:@"%s %s", h.name.c_str(), h.id.c_str()];
			[(h.custom ? own : builtIn) addObject:r];
		}
		if (!status.empty())	// 2026-10-31 (game batch 108)
			[out addObject:ModSection(@"Now playing", nil, @[ModRow(@(status.c_str()), @"The job under way", nil, @"play.circle.fill"), cancel])];
		if (builtIn.count)
			[out addObject:ModSection(@"The port's heists", nil, builtIn)];
		if (own.count)
			[out addObject:ModSection(@"Your heists", nil, own)];
		[out addObject:ModSection(@"Make your own", @"A heist is a small JSON file in Documents/Rockstar Games/GTA V/Online/heists (on iPhone: the Files app, On My iPhone › GTA V): its steps (go to, get in, take out, hold by a keypad or drill, grab the cash, lose the cops), its peds and vehicles. In a session every player needs the same file. Start from the port's: this writes them into heists/examples.",
		                          @[ModRow(@"Write the example heists", @"The port's heists as files to copy and change", @"ui:heistexamples", @"doc.badge.plus")])];
		out.firstObject.footer = status.empty() ? @"Pick one: it starts when you go back to the game. In a session the host's heist takes everyone along. At the cash, E (the prompted button) grabs it: tap it for each handful." : @"Picking another quits the one under way.";
		return out;
	}
	NSMutableArray<CMRow *> *rows = [NSMutableArray array];
	NSString *group = nil;
	for (const JobEntry &j : kJobs)
	{
		if (j.kind != kind) continue;
		if (!group || ![group isEqualToString:@(j.group)])
		{
			if (rows.count) [out addObject:ModSection(group, nil, rows)];
			rows = [NSMutableArray array];
			group = @(j.group);
		}
		NSString *about = @(j.about);
		CMRow *r = ModRow(@(j.name), [NSString stringWithFormat:@"%@ · %@", JobPlayers(j), about], 
		                  [NSString stringWithFormat:@"online job %d %s %d %d", kind, j.id, s_jobOpponents, s_jobLaps], nil);
		r.find = [NSString stringWithFormat:@"%s %s", j.name, j.group];
		[rows addObject:r];
	}
	if (rows.count) [out addObject:ModSection(group, nil, rows)];
	if (out.count)
	{
		out.firstObject.footer = nil;
		out.lastObject.footer = status.empty() ? @"Pick one: it starts when you go back to the game." : @"Picking another quits the one under way.";
	}
	return out;
}
// The Jobs page's own settings ("ui:job..."); true if the code was one
static bool JobUiAction(NSString *code)
{
	if ([code isEqualToString:@"ui:jobopponents"]) { static const int k[] = { 0, 1, 3, 5, 7 }; int i = 0; while (i < 5 && k[i] != s_jobOpponents) i++; s_jobOpponents = k[(i + 1) % 5]; return true; }
	if ([code isEqualToString:@"ui:joblaps"]) { s_jobLaps = s_jobLaps % 5 + 1; return true; }
	return false;
}

// ---------------------------------------------------------------- Favourites (2026-11-01)
// The user's list: "option to favorite a character from the skins in trainer" / "... a vehicle from the vehicle spawner".
// A starred row (its command: "skin <model>", "spawn <model>", add-on ones too) shows with a ★ and again in a Favourites
// section at the top of its page. Starred with a swipe (iOS), F or the row's menu (Mac), Y on a controller; kept in
// Documents/Rockstar Games/GTA V/trainer_favourites.json.
static NSMutableOrderedSet<NSString *> *Favourites()
{
	static NSMutableOrderedSet<NSString *> *s_favourites;
	if (!s_favourites)
	{
		NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/Rockstar Games/GTA V/trainer_favourites.json"];
		NSDictionary *d = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] ?: [NSData data] options:0 error:nil];
		s_favourites = [NSMutableOrderedSet orderedSet];
		if ([d isKindOfClass:NSDictionary.class] && [d[@"favourites"] isKindOfClass:NSArray.class])
			for (id code in d[@"favourites"])
				if ([code isKindOfClass:NSString.class]) [s_favourites addObject:code];
	}
	return s_favourites;
}
static bool FavouriteCode(NSString *code) { return [code hasPrefix:@"skin "] || [code hasPrefix:@"spawn "] || [code hasPrefix:@"guard "]; }	// batch 157: guard
static bool IsFavourite(NSString *code) { return code && [Favourites() containsObject:code]; }
// Starred or not now; true if the row is one that can be
static bool ToggleFavourite(NSString *code)
{
	if (!FavouriteCode(code)) return false;
	NSMutableOrderedSet<NSString *> *f = Favourites();
	if ([f containsObject:code]) [f removeObject:code];
	else [f addObject:code];
	NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/Rockstar Games/GTA V"];
	[NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
	[[NSJSONSerialization dataWithJSONObject:@{ @"favourites": f.array } options:NSJSONWritingPrettyPrinted error:nil]
		writeToFile:[dir stringByAppendingPathComponent:@"trainer_favourites.json"] atomically:YES];
	return true;
}
// The page's starred rows marked, and copied into a Favourites section at its top
static NSArray<CMSection *> *WithFavourites(NSArray<CMSection *> *sections)
{
	NSMutableArray<CMRow *> *starred = [NSMutableArray array];
	NSMutableSet<NSString *> *seen = [NSMutableSet set];
	for (CMSection *s in sections)
		for (CMRow *r in s.rows)
			if (IsFavourite(r.code))
			{
				if (![r.title hasPrefix:@"★ "]) r.title = [@"★ " stringByAppendingString:r.title];
				if (![seen containsObject:r.code])
				{
					[seen addObject:r.code];
					[starred addObject:r];
				}
			}
	CMSection *fav = [CMSection new];
	fav.name = @"★ Favourites";
#if TARGET_OS_IPHONE
	fav.footer = starred.count ? nil : @"Swipe a row left to star it (Y on a controller): it shows here.";
#else
	fav.footer = starred.count ? nil : @"Star a row with F or its right-click menu (Y on a controller): it shows here.";
#endif
	NSArray<NSString *> *order = Favourites().array;	// in the order they were starred
	fav.rows = [starred sortedArrayUsingComparator:^NSComparisonResult(CMRow *a, CMRow *b) {
		return [@([order indexOfObject:a.code]) compare:@([order indexOfObject:b.code])];
	}];
	return [@[fav] arrayByAddingObjectsFromArray:sections];
}
// 2026-11-02 (the user's list: the trainer's tags, "Favorites, Recently Used, Modded, ..."): the skins, vehicles and
// places last picked, newest first (NSUserDefaults "trainerRecent", 12 at most), in a section after Favourites
static bool RecentCode(NSString *code)
{
	return [code hasPrefix:@"skin "] || [code hasPrefix:@"spawn "] || [code hasPrefix:@"teleport "] || [code hasPrefix:@"interior "];
}
static void NoteRecent(NSString *code)
{
	if (!RecentCode(code)) return;
	NSMutableArray<NSString *> *recent = [([NSUserDefaults.standardUserDefaults stringArrayForKey:@"trainerRecent"] ?: @[]) mutableCopy];
	[recent removeObject:code];
	[recent insertObject:code atIndex:0];
	while (recent.count > 12) [recent removeLastObject];
	[NSUserDefaults.standardUserDefaults setObject:recent forKey:@"trainerRecent"];
}
static NSArray<CMSection *> *WithRecent(NSArray<CMSection *> *sections)
{
	NSMutableDictionary<NSString *, CMRow *> *byCode = [NSMutableDictionary dictionary];
	for (CMSection *s in sections)
		for (CMRow *r in s.rows)
			if (r.code && !byCode[r.code]) byCode[r.code] = r;
	NSMutableArray<CMRow *> *rows = [NSMutableArray array];
	for (NSString *code in [NSUserDefaults.standardUserDefaults stringArrayForKey:@"trainerRecent"])
		if (CMRow *r = byCode[code]) [rows addObject:r];
	if (!rows.count) return sections;
	CMSection *recent = [CMSection new];
	recent.name = @"Recently used";
	recent.rows = rows;
	NSMutableArray<CMSection *> *out = [sections mutableCopy];
	[out insertObject:recent atIndex:out.count && [out[0].name isEqualToString:@"★ Favourites"] ? 1 : 0];
	return out;
}

static NSArray<CMSection *> *JobsSections(int page);	// below
static NSArray<CMSection *> *WorkSections();			// below
// ---- GTA VI (2026-11-06, game batch 140): its two characters ----
// Game batch 141: one row each (the one you're playing: back to their own look after a skin), on the first page and on
// Skins; the switch is mostly the character wheel's button now (macport_gta6.cpp), the footer says so
static CMSection *Gta6Section()
{
	CMSection *s = [CMSection new];
	s.name = @"GTA VI";
	s.footer = @"Hold Switch for Jason and Lucia's cards, left or right picks, let go to switch; a tap switches. The one you aren't playing waits where you left them, with a blip on the radar.";
	s.rows = @[RowFrom(Item{ "Jason", "Play as Jason", ITEM_COMMAND, "gta6 jason", 0, 0, "person.fill" }),
	           RowFrom(Item{ "Lucia", "Play as Lucia", ITEM_COMMAND, "gta6 lucia", 0, 0, "person.fill" }),
	           RowFrom(Item{ "Next outfit", "The mod's outfits for the one you're playing", ITEM_COMMAND, "gta6 outfit", 0, 0, "tshirt.fill" })];
	return s;
}

static NSArray<CMSection *> *PageSections(int page)
{
	if (IsSquadPage(page))	// batch 157: one bodyguard's page (before the Jobs pages, whose numbers run on from 1200)
		return SquadSections(page);
	if (page == PAGE_ONLINE)
		return OnlineSections();
	if (page == PAGE_WORK)	// 2026-11-01
		return WorkSections();
	if (page == PAGE_OUTFITS)	// 2026-11-02 (game batch 121)
		return OutfitSections();
	if (page == PAGE_NAMECOLOUR)
		return NameColourSections();
	if (page == PAGE_WEAPONRULES)	// batch 153
		return WeaponRulesSections();
	if (page == PAGE_MODS)
		return ModsSections();
	if (IsModsPage(page))
		return ModChoiceSections(page);
	if (IsClothesPage(page))	// 2026-10-30 (before the Jobs pages, whose numbers run on from 1200)
		return ClothesSections(page);
	if (IsArmouryPage(page))	// 2026-10-30, game batch 105
		return ArmourySections(page);
	if (page == PAGE_JOBS || page >= PAGE_JOBLIST)
		return JobsSections(page);
	if (page == PAGE_SPAWN)
		if (NSArray<CMSection *> *vehicles = VehicleSections()) return WithRecent(WithFavourites(vehicles));	// 2026-11-01
	const NSUInteger vehicles = page == PAGE_ROOT ? VehicleCount() : 0, interiors = page == PAGE_ROOT ? InteriorCount() : 0;
	NSMutableArray<CMSection *> *out = [NSMutableArray array];
	for (const Section &sec : kPages[page].sections)
	{
		CMSection *s = [CMSection new];
		s.name = sec.title ? @(sec.title) : nil;
		s.footer = sec.footer ? @(sec.footer) : nil;
		if (Gta6Playing()) s.footer = Gta6Clean(s.footer);	// 2026-11-08
		NSMutableArray<CMRow *> *rows = [NSMutableArray array];
		for (const Item &item : sec.items)
		{
			if (Gta6Playing() && Gta6HidesItem(item)) continue;	// 2026-11-08: nothing of GTA Online in GTA VI's trainer
			if (OnlineHidesItem(item)) continue;	// game batch 172: no griefing or game-breaking parts in GTA Online
			if (item.kind == ITEM_TOGGLE && item.bit == TR_GOD && compat_OnlineMode() != 0 && OthersInSession())
				continue;	// 2026-11-01 (game batch 117): no God mode in GTA Online; 2026-11-05 (game batch 136): while alone, yes
			CMRow *r = RowFrom(item);
			if (Gta6Playing()) r.detail = Gta6Clean(r.detail);	// 2026-11-08
			if (const char *online = OnlineDetail(item)) r.detail = @(online);	// game batch 172
			if (vehicles && item.kind == ITEM_PAGE && item.page == PAGE_SPAWN)
				r.detail = [NSString stringWithFormat:@"All %lu vehicles in this game's data", (unsigned long)vehicles];
			if (interiors && item.kind == ITEM_PAGE && item.page == PAGE_TELEPORT)
				r.detail = [NSString stringWithFormat:@"Waypoint, places and %lu interiors", (unsigned long)interiors];
			[rows addObject:r];
		}
		if (!rows.count && sec.items.size())
			continue;	// game batch 172: every row left out (GTA Online's Weapons switches): no empty heading
		s.rows = rows;
		[out addObject:s];
	}
	if (page == PAGE_ROOT && Gta6Playing())	// 2026-11-06 (game batch 140): GTA VI's two characters, first
		[out insertObject:Gta6Section() atIndex:0];
	if (page == PAGE_TELEPORT)
		if (NSArray<CMSection *> *rooms = InteriorSections()) [out addObjectsFromArray:rooms];
	if (page == PAGE_TELEPORT)	// 2026-11-13 (game batch 153): the player's saved places, after the waypoint
		[out insertObject:PlacesSection() atIndex:MIN((NSUInteger)1, out.count)];
	if (page == PAGE_TELEPORT)	// 2026-11-02
		return WithRecent(out);
	if (page == PAGE_GUARDS)	// 2026-11-13 (game batch 153): after the two hire lists; batch 157: DLC and your mods apart
		[out insertObjects:GuardModSections() atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(MIN((NSUInteger)2, out.count), GuardModSections().count)]];
	if (page == PAGE_GUARDS)	// batch 157: who's with the player first, the starred hires after the lists
	{
		[out insertObject:ActiveSquadSection() atIndex:0];
		NSMutableArray<CMSection *> *starred = [WithFavourites(out) mutableCopy];
		CMSection *fav = starred.firstObject;
		[starred removeObjectAtIndex:0];
		NSUInteger after = 0;
		for (NSUInteger i = 0; i < starred.count; i++)
			if ([starred[i].name hasPrefix:@"From "]) after = i + 1;
		[starred insertObject:fav atIndex:MAX(after, MIN((NSUInteger)3, starred.count))];
		return starred;
	}
	if (page == PAGE_SKINS)	// batch 157: Rockstar's DLC characters and the player's own mods apart
	{
		NSArray<CMSection *> *addons = AddonPedSections();
		[out insertObjects:addons atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, addons.count)]];
	}
	if (page == PAGE_SKINS)	// 2026-11-02 (the user: "change to any skin beyond the few listed"): every one the game has
		[out addObjectsFromArray:AllPedSections()];
	if (page == PAGE_SKINS && Gta6Playing())	// 2026-11-06 (game batch 141): GTA VI's two instead of the Online character
		[out insertObject:Gta6Section() atIndex:0];
	else if (page == PAGE_SKINS && compat_OnlineMode() != 0)	// 2026-10-31 (game batch 108): "can i return back to my online charater?"
	{
		CMSection *me = [CMSection new];
		me.name = @"GTA Online";
		me.rows = @[RowFrom(Item{ "Your Online character", "Back to the one you made: face, hair, clothes", ITEM_COMMAND, "online me", 0, 0, "person.crop.circle.badge.checkmark" })];
		[out insertObject:me atIndex:0];
	}
	if (page == PAGE_SKINS)	// 2026-11-01
		return WithRecent(WithFavourites(out));
	if (page == PAGE_INTERACT && compat_OnlineMode() != 0 && !Gta6Playing())	// batch 157: GTA Online's own, first
	{
		CMSection *online = [CMSection new];
		online.name = @"GTA Online";
		online.footer = @"The player list also comes up with Z, or a controller's d-pad down.";
		online.rows = @[RowFrom(Item{ "Players", "The session's players for 10 seconds, on the right", ITEM_COMMAND, "interact players", 0, 0, "person.3.fill" }),
		                RowFrom(Item{ "Passive mode", "Nobody can hurt you, you can't hurt anyone", ITEM_TOGGLE, NULL, TR_PASSIVE, 0, NULL }),
		                RowFrom(Item{ "Chat", "A message to everyone in the session", ITEM_COMMAND, "ui:chat", 0, 0, "bubble.left.fill" })];
		[out insertObject:online atIndex:0];
	}
	else if (page == PAGE_INTERACT && compat_OnlineFreemode() && !Gta6Playing())	// game batch 170: Rockstar's GTA Online (passive: its own menu's)
	{
		CMSection *online = [CMSection new];
		online.name = @"GTA Online";
		online.footer = @"The player list also comes up with Z, or a controller's d-pad down. The trainer's GTA Online page lists them too, with their IDs; the host kicks from there.";
		online.rows = @[RowFrom(Item{ "Players", "The session's players for 10 seconds, on the right", ITEM_COMMAND, "interact players", 0, 0, "person.3.fill" }),
		                RowFrom(Item{ "Chat", "A message to everyone in the session", ITEM_COMMAND, "ui:chat", 0, 0, "bubble.left.fill" })];
		[out insertObject:online atIndex:0];
	}
	return out;
}

#if TARGET_OS_IPHONE
// 2026-11-13 (game batch 153, a supporter's wishlist: "trainer menu scale & opacity sliders"): the menu's size and how
// much of the game shows through it (the app's defaults "trainerScale", "trainerOpacity"), from the sliders button by
// Done. Full size and opaque, as before, is the sheet it always was; otherwise it lies over the game, which shows around
// and through it (a tap beside it closes it).
static double TrainerScale() { const double v = [NSUserDefaults.standardUserDefaults doubleForKey:@"trainerScale"]; return v >= 0.5 && v <= 1 ? v : 1; }
static double TrainerOpacity() { const double v = [NSUserDefaults.standardUserDefaults doubleForKey:@"trainerOpacity"]; return v >= 0.4 && v <= 1 ? v : 1; }
// 2026-11-21 (game batch 161, the user: "when i wanna change clothing via a trainer, i cannot see what clothes im changing on the
// character because ... the trainer is fullscreen/pretty big on the phone - would be good to again utilize the same kind of fake
// character edit in the del perro pier as before"): the dressing room. While the Clothes pages are open in GTA Online's own
// scripts, the trainer is a panel at the right over the game and the game stages the character on the Del Perro pier, in the
// rest of the screen ("online dress on <share>" / "off", macport_online.cpp MacportDressCommand)
static bool s_dressing = false;
static const double kDressShare = 0.46;	// the panel's share of the screen's width (IsClothesPage: above)
static bool TrainerOverGame() { return s_dressing || TrainerScale() < 0.99 || TrainerOpacity() < 0.99; }
static NSString *const kTrainerDisplayChanged = @"CMTrainerDisplayChanged";
static UIBarButtonItem *TrainerDisplayButton()
{
	UIDeferredMenuElement *choices = [UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
		NSMutableArray<UIMenuElement *> *size = [NSMutableArray array], *see = [NSMutableArray array];
		for (NSArray *o in @[@[@"Full", @1.0], @[@"Large", @0.88], @[@"Medium", @0.76], @[@"Small", @0.64]])
		{
			const double v = [o[1] doubleValue];
			UIAction *a = [UIAction actionWithTitle:o[0] image:nil identifier:nil handler:^(UIAction *) {
				[NSUserDefaults.standardUserDefaults setDouble:v forKey:@"trainerScale"];
				[NSNotificationCenter.defaultCenter postNotificationName:kTrainerDisplayChanged object:nil];
			}];
			a.state = fabs(TrainerScale() - v) < 0.01 ? UIMenuElementStateOn : UIMenuElementStateOff;
			[size addObject:a];
		}
		for (NSArray *o in @[@[@"Off", @1.0], @[@"A little", @0.88], @[@"More", @0.76], @[@"Most", @0.62]])
		{
			const double v = [o[1] doubleValue];
			UIAction *a = [UIAction actionWithTitle:o[0] image:nil identifier:nil handler:^(UIAction *) {
				[NSUserDefaults.standardUserDefaults setDouble:v forKey:@"trainerOpacity"];
				[NSNotificationCenter.defaultCenter postNotificationName:kTrainerDisplayChanged object:nil];
			}];
			a.state = fabs(TrainerOpacity() - v) < 0.01 ? UIMenuElementStateOn : UIMenuElementStateOff;
			[see addObject:a];
		}
		completion(@[[UIMenu menuWithTitle:@"Size" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:size],
		             [UIMenu menuWithTitle:@"See-through" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:see]]);
	}];
	UIBarButtonItem *item = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"slider.horizontal.3"]
	                                                          menu:[UIMenu menuWithTitle:@"This menu" children:@[choices]]];
	item.accessibilityLabel = @"Menu size and see-through";
	return item;
}

@interface CMListController : UITableViewController <UISearchResultsUpdating>
- (instancetype)initWithPage:(int)page;
- (int)page;	// batch 157
- (void)restoreScroll;
- (void)padPressed:(MPPadButton)button;
- (NSArray<NSString *> *)chipNames;	// 2026-11-02: the page's tags (its groups), none for a short page
@property (nonatomic, copy) NSString *chip;	// ... the one shown (kAllChip: all of them)
@end
// 2026-11-02 (the user's list: the trainer redesigned "for better access": a fixed sidebar of the main categories on the
// left and category tags on top - Favorites, Recently Used, Modded, Cars, SUVs, ... - as the Android version has, not
// endless scrolling): CMTrainerController, the sidebar with the page beside it; CMPageController, a page: its tags in a
// row that stays put over its rows, a tag showing its group alone
static NSString *const kAllChip = @"All";
@interface CMPageController : UIViewController
- (instancetype)initWithPage:(int)page;
@property (nonatomic, readonly) CMListController *list;
- (void)chipsChanged;
- (bool)stepChip:(int)d;
- (void)rememberChip;	// batch 157
@end
@interface CMTrainerController : UIViewController <UITableViewDataSource, UITableViewDelegate>
- (instancetype)initWithPage:(int)page;
- (void)stepCategory:(int)d;
- (void)setDressing:(bool)on page:(int)page;	// game batch 161: the dressing room
@end

// 2026-10-24: a game controller drives the trainer (padfocus.h): up / down move a ring over the rows (LB / RB a section
// at a time), A picks, left / right switch a toggle off / on, B goes back a page (out of the trainer at its first), View
// or Menu close it. It holds the pad while it shows, so the pause menu behind it doesn't get the presses.
@interface CMNavController : UINavigationController <MPPadTarget>
@end
@implementation CMNavController
- (void)viewDidAppear:(BOOL)animated
{
	[super viewDidAppear:animated];
	MPPadPush(self);
}
- (void)viewDidDisappear:(BOOL)animated
{
	[super viewDidDisappear:animated];
	if (self.isBeingDismissed || !self.presentingViewController) MPPadPop(self);
}
- (void)padPressed:(MPPadButton)button
{
	if (button == MPPadOptions || button == MPPadMenu)
	{
		[self dismissViewControllerAnimated:YES completion:nil];
		return;
	}
	if ((button == MPPadLT || button == MPPadRT) && [self.parentViewController isKindOfClass:CMTrainerController.class])
	{
		[(CMTrainerController *)self.parentViewController stepCategory:button == MPPadRT ? 1 : -1];	// 2026-11-02: the sidebar
		return;
	}
	if ([self.topViewController isKindOfClass:CMPageController.class]) [((CMPageController *)self.topViewController).list padPressed:button];
	else if ([self.topViewController isKindOfClass:CMListController.class]) [(CMListController *)self.topViewController padPressed:button];
	else if (button == MPPadB && self.viewControllers.count == 1)	// 2026-11-03: an add-on's page (modhost.h): B at its first closes
		[self dismissViewControllerAnimated:YES completion:nil];
	else if ([self.topViewController respondsToSelector:@selector(padPressed:)])
		[(id<MPPadTarget>)self.topViewController padPressed:button];
}
@end

@implementation CMListController
{
	int _page;
	NSIndexPath *_padPath;	// the controller's row, nil until it's used
	NSArray<CMSection *> *_all, *_shown;	// the page's sections; _shown: what a search (or the tag) leaves of them
}
- (UINavigationItem *)navigationItem	// 2026-11-02: in a CMPageController its own (the bar shows that one)
{
	UIViewController *parent = self.parentViewController;
	return [parent isKindOfClass:CMPageController.class] ? parent.navigationItem : [super navigationItem];
}
// 2026-11-02: what the page shows: a search's matches in all its groups, else the tag's group (all with kAllChip)
- (void)refilter
{
	NSString *q = [self.navigationItem.searchController.searchBar.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
	if (q.length)
	{
		NSMutableArray<CMSection *> *out = [NSMutableArray array];
		for (CMSection *s in _all)
		{
			NSArray<CMRow *> *rows = [s.rows filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(CMRow *r, NSDictionary *) {
				return [r.find ?: r.title rangeOfString:q options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch].location != NSNotFound;
			}]];
			if (!rows.count) continue;
			CMSection *f = [CMSection new];
			f.name = s.name;
			f.footer = s.footer;
			f.counted = s.counted;
			f.rows = rows;
			[out addObject:f];
		}
		_shown = out;
	}
	else if (_chip && ![_chip isEqualToString:kAllChip] && [self chipNames].count)
	{
		NSString *chip = _chip;
		NSArray<CMSection *> *only = [_all filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(CMSection *s, NSDictionary *) {
			return [s.name isEqualToString:chip];
		}]];
		_shown = only.count ? only : _all;
	}
	else
		_shown = _all;
	if ([self.parentViewController isKindOfClass:CMPageController.class]) [(CMPageController *)self.parentViewController chipsChanged];
}
- (NSArray<NSString *> *)chipNames
{
	NSUInteger rows = 0, groups = 0;
	for (CMSection *s in _all)
		if (s.rows.count && s.name.length) { rows += s.rows.count; groups++; }
	if (rows < 24 || groups < 3) return @[];
	NSMutableArray<NSString *> *out = [NSMutableArray array];
	for (CMSection *s in _all)
		if (s.rows.count && s.name.length && ![out containsObject:s.name]) [out addObject:s.name];
	[out addObject:kAllChip];
	return out;
}
- (void)setChip:(NSString *)chip
{
	if (self.isViewLoaded && _chip) [self saveScroll];	// batch 157: where the old tag was left
	_chip = [chip copy];
	[self refilter];
	_padPath = nil;
	[self.tableView reloadData];
	[self.tableView setContentOffset:CGPointMake(0, -self.tableView.adjustedContentInset.top) animated:NO];
	[self restoreScroll];
}
// batch 157 (a tester: "scroll memory"): each page's place in its list (and its tag's), kept in the defaults
// ("trainerScroll"), back when the page or tag shows again; pages of the game's own lists and the main ones only
- (int)page { return _page; }
- (NSString *)scrollKey
{
	if (_page >= PAGE_COUNT && !IsClothesPage(_page)) return nil;
	if (self.navigationItem.searchController.searchBar.text.length) return nil;	// not a search's place
	return [NSString stringWithFormat:@"%d|%@", _page, _chip ?: @""];
}
- (void)saveScroll
{
	NSString *key = [self scrollKey];
	if (!key || !self.isViewLoaded) return;
	NSMutableDictionary *d = [([NSUserDefaults.standardUserDefaults dictionaryForKey:@"trainerScroll"] ?: @{}) mutableCopy];
	d[key] = @(self.tableView.contentOffset.y + self.tableView.adjustedContentInset.top);
	[NSUserDefaults.standardUserDefaults setObject:d forKey:@"trainerScroll"];
}
- (void)restoreScroll
{
	NSString *key = [self scrollKey];
	NSNumber *y = key ? [NSUserDefaults.standardUserDefaults dictionaryForKey:@"trainerScroll"][key] : nil;
	if (!y || !self.isViewLoaded) return;
	[self.tableView layoutIfNeeded];
	const CGFloat top = -self.tableView.adjustedContentInset.top;
	const CGFloat most = MAX(top, self.tableView.contentSize.height - self.tableView.bounds.size.height + self.tableView.adjustedContentInset.bottom);
	[self.tableView setContentOffset:CGPointMake(0, MIN(MAX(top, y.doubleValue + top), most)) animated:NO];
}
- (void)viewWillDisappear:(BOOL)animated
{
	[super viewWillDisappear:animated];
	[self saveScroll];
}
- (instancetype)initWithPage:(int)page
{
	if ((self = [super initWithStyle:UITableViewStyleInsetGrouped]))
	{
		_page = page;
		_all = _shown = PageSections(page);
		self.title = PageTitle(page);
		self.navigationItem.rightBarButtonItems = @[[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
		                                                                                         target:self action:@selector(done)],
		                                            TrainerDisplayButton()];	// 2026-11-13 (game batch 153): size, see-through
		NSUInteger n = 0;
		for (CMSection *s in _all) n += s.counted ? s.rows.count : 0;
		if (n || page == PAGE_GUARDS)	// the game's whole lists (vehicles, interiors): a search field over the page (batch 157: the bodyguards)
		{
			UISearchController *search = [[UISearchController alloc] initWithSearchResultsController:nil];
			search.searchResultsUpdater = self;
			search.obscuresBackgroundDuringPresentation = NO;
			search.searchBar.placeholder = page == PAGE_SPAWN ? [NSString stringWithFormat:@"Search %lu vehicles", (unsigned long)n] :
			                               page == PAGE_SKINS ? [NSString stringWithFormat:@"Search %lu characters", (unsigned long)n] :
			                               page == PAGE_GUARDS ? @"Search bodyguards and mods" : @"Search places";	// batch 157
			self.navigationItem.searchController = search;
			self.navigationItem.hidesSearchBarWhenScrolling = NO;
			self.definesPresentationContext = YES;
		}
	}
	return self;
}
- (CMRow *)rowAt:(NSIndexPath *)p { return _shown[p.section].rows[p.row]; }
// The Online page follows the session (2026-10-29): rebuilt when what the game reports changes
- (void)viewWillAppear:(BOOL)animated
{
	[super viewWillAppear:animated];
	[self restoreScroll];	// batch 157
	if (compat_OnlineFreemode() && (IsClothesPage(_page) || s_dressing))	// game batch 161: the dressing room follows the Clothes pages
	{
		UIViewController *vc = self.parentViewController;
		while (vc && ![vc isKindOfClass:CMTrainerController.class]) vc = vc.parentViewController;
		const bool clothes = IsClothesPage(_page);
		const int page = clothes ? PAGE_CLOTHES : _page;
		__weak CMTrainerController *trainer = (CMTrainerController *)vc;
		if (vc)	// after the page's push or pop (the trainer may be shown again)
			dispatch_async(dispatch_get_main_queue(), ^{ [trainer setDressing:clothes page:page]; });
	}
	if (_page == PAGE_GUARDS || IsSquadPage(_page))	// batch 157: the bodyguards as the game reports them
	{
		__weak CMListController *weakSelf = self;
		__block std::string lastGuards = GuardsText();
		[NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
			CMListController *me = weakSelf;
			if (!me || !me.view.window) { [timer invalidate]; return; }
			const std::string now = GuardsText();
			if (now == lastGuards) return;
			lastGuards = now;
			me->_all = PageSections(me->_page);
			[me refilter];
			[me.tableView reloadData];
			if (IsSquadPage(me->_page)) me.title = me.parentViewController.title = PageTitle(me->_page);
		}];
		return;
	}
	if (_page != PAGE_ONLINE) return;
	__weak CMListController *weakSelf = self;
	__block std::string last = online_session_info();
	[NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
		CMListController *me = weakSelf;
		if (!me || !me.view.window) { [timer invalidate]; return; }
		const std::string now = online_session_info();
		if (now == last) return;
		last = now;
		me->_all = PageSections(PAGE_ONLINE);
		[me refilter];
		[me.tableView reloadData];
	}];
}
- (void)done { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)updateSearchResultsForSearchController:(UISearchController *)search
{
	[self refilter];
	_padPath = nil;
	[self.tableView reloadData];
}
- (void)viewDidAppear:(BOOL)animated
{
	[super viewDidAppear:animated];
	if (!_padPath && MPPadSymbol(MPPadA)) [self padMoveTo:[NSIndexPath indexPathForRow:0 inSection:0]];	// a controller: ring at once
}
// the ring: the row's background outlined, as the launcher's focus ring
- (void)padStyle:(UITableViewCell *)cell at:(NSIndexPath *)p
{
	UIBackgroundConfiguration *bg = [UIBackgroundConfiguration listGroupedCellConfiguration];
	if ([p isEqual:_padPath])
	{
		bg.strokeColor = UIColor.whiteColor;
		bg.strokeWidth = 2.5;
		bg.backgroundColor = [UIColor colorWithWhite:0.36 alpha:1];	// the stroke's top and bottom hide under the next rows
	}
	cell.backgroundConfiguration = bg;
}
- (void)padMoveTo:(NSIndexPath *)p
{
	UITableView *t = self.tableView;
	if (p.section < 0 || p.section >= t.numberOfSections || p.row < 0 || p.row >= [t numberOfRowsInSection:p.section]) return;
	NSIndexPath *old = _padPath;
	_padPath = p;
	if (old) if (UITableViewCell *c = [t cellForRowAtIndexPath:old]) [self padStyle:c at:old];
	[t scrollToRowAtIndexPath:p atScrollPosition:UITableViewScrollPositionNone animated:YES];
	if (UITableViewCell *c = [t cellForRowAtIndexPath:p]) [self padStyle:c at:p];
}
- (void)padStep:(NSInteger)d	// the next / previous row, over section ends
{
	UITableView *t = self.tableView;
	NSInteger s = _padPath.section, r = _padPath.row + d;
	while (s >= 0 && s < t.numberOfSections && (r < 0 || r >= [t numberOfRowsInSection:s]))
	{
		s += d;
		if (s < 0 || s >= t.numberOfSections) return;
		r = d > 0 ? 0 : [t numberOfRowsInSection:s] - 1;
	}
	[self padMoveTo:[NSIndexPath indexPathForRow:r inSection:s]];
}
- (void)padPressed:(MPPadButton)button
{
	if (!_padPath)	// the first press shows the ring
	{
		if (button != MPPadB) { [self padMoveTo:[NSIndexPath indexPathForRow:0 inSection:0]]; return; }
	}
	UITableView *t = self.tableView;
	UISwitch *sw = nil;
	if (_padPath && [self rowAt:_padPath].kind == ITEM_TOGGLE)
		sw = (UISwitch *)[t cellForRowAtIndexPath:_padPath].accessoryView;
	switch (button)
	{
	case MPPadUp: [self padStep:-1]; break;
	case MPPadDown: [self padStep:1]; break;
	case MPPadLB:
	case MPPadRB:
	{
		if ([self.parentViewController isKindOfClass:CMPageController.class] &&
		    [(CMPageController *)self.parentViewController stepChip:button == MPPadRB ? 1 : -1])
			break;	// 2026-11-02: the next / previous tag
		const NSInteger s = _padPath.section + (button == MPPadRB ? 1 : -1);
		if (s >= 0 && s < t.numberOfSections) [self padMoveTo:[NSIndexPath indexPathForRow:0 inSection:s]];
		else if (button == MPPadLB) [self padMoveTo:[NSIndexPath indexPathForRow:0 inSection:0]];
		break;
	}
	case MPPadLeft:
	case MPPadRight:
		if ([sw isKindOfClass:UISwitch.class] && sw.on != (button == MPPadRight))
		{
			[sw setOn:button == MPPadRight animated:YES];
			[self toggled:sw];
		}
		break;
	case MPPadA:
		if ([sw isKindOfClass:UISwitch.class])
		{
			[sw setOn:!sw.on animated:YES];
			[self toggled:sw];
		}
		else [self tableView:t didSelectRowAtIndexPath:_padPath];
		break;
	case MPPadB:
		if (self.navigationController.viewControllers.count > 1) [self.navigationController popViewControllerAnimated:YES];
		else [self done];
		break;
	case MPPadY:	// 2026-11-01: star the row (Skins, Spawn a vehicle)
		if (_padPath) [self toggleFavouriteAt:_padPath];
		break;
	default:
		break;
	}
}
// 2026-11-01: a row starred or not; the page again (with its search)
- (void)toggleFavouriteAt:(NSIndexPath *)p
{
	CMRow *item = [self rowAt:p];
	if (!ToggleFavourite(item.code)) return;
	self.navigationItem.prompt = IsFavourite(item.code) ? [NSString stringWithFormat:@"%@ is a favourite", [item.title stringByReplacingOccurrencesOfString:@"★ " withString:@""]]
	                                                   : @"Not a favourite any more";
	_all = PageSections(_page);
	[self refilter];
	_padPath = nil;
	[self.tableView reloadData];
}
- (UISwipeActionsConfiguration *)tableView:(UITableView *)t trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)p
{
	CMRow *item = [self rowAt:p];
	__weak CMListController *me = self;
	if (IsOutfitCode(item.code))	// 2026-11-02 (game batch 121): a saved outfit off the list
	{
		NSString *code = item.code, *name = item.title;
		UIContextualAction *remove = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:@"Remove"
			handler:^(UIContextualAction *, UIView *, void (^done)(BOOL)) {
				const int i = OutfitIndex(code);
				if (i >= 0) online_remove_outfit((size_t)i);
				if (i >= 0 && s_outfitWorn >= i) s_outfitWorn = s_outfitWorn == i ? -1 : s_outfitWorn - 1;
				CMListController *list = me;
				if (list)
				{
					list.navigationItem.prompt = [NSString stringWithFormat:@"%@ is off the list", name];
					list->_all = PageSections(list->_page);
					[list refilter];
					[list.tableView reloadData];
				}
				done(YES);
			}];
		return [UISwipeActionsConfiguration configurationWithActions:@[remove]];
	}
	if (!FavouriteCode(item.code)) return nil;
	UIContextualAction *star = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal title:IsFavourite(item.code) ? @"Unstar" : @"★ Star"
		handler:^(UIContextualAction *, UIView *, void (^done)(BOOL)) {
			[me toggleFavouriteAt:p];
			done(YES);
		}];
	star.backgroundColor = UIColor.systemOrangeColor;
	UISwipeActionsConfiguration *c = [UISwipeActionsConfiguration configurationWithActions:@[star]];
	c.performsFirstActionWithFullSwipe = YES;
	return c;
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)t { return (NSInteger)_shown.count; }
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s { return (NSInteger)_shown[s].rows.count; }
- (NSString *)tableView:(UITableView *)t titleForHeaderInSection:(NSInteger)s { return _shown[s].header; }
- (NSString *)tableView:(UITableView *)t titleForFooterInSection:(NSInteger)s { return _shown[s].footer; }
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)p
{
	UITableViewCell *cell = [t dequeueReusableCellWithIdentifier:@"c"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"c"];
	CMRow *item = [self rowAt:p];
	UIListContentConfiguration *c = cell.defaultContentConfiguration;
	c.text = item.title;
	c.secondaryText = item.detail;
	c.secondaryTextProperties.color = UIColor.secondaryLabelColor;
	if (item.symbol) c.image = [UIImage systemImageNamed:item.symbol];
	cell.contentConfiguration = c;
	cell.accessoryView = nil;
	cell.accessoryType = item.kind == ITEM_PAGE ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
	cell.selectionStyle = UITableViewCellSelectionStyleDefault;
	[self padStyle:cell at:p];
	if (item.kind == ITEM_TOGGLE)
	{
		UISwitch *sw = [UISwitch new];
		sw.on = item.bit ? (compat_TrainerToggles() & item.bit) != 0 : [NSUserDefaults.standardUserDefaults boolForKey:item.code];
		sw.tag = item.bit ? __builtin_ctzll(item.bit) : 0;	// the bit's number
		sw.accessibilityIdentifier = item.bit ? nil : item.code;	// 2026-11-09: no bit: an app setting of that name
		[sw addTarget:self action:@selector(toggled:) forControlEvents:UIControlEventValueChanged];
		cell.accessoryView = sw;
		cell.selectionStyle = UITableViewCellSelectionStyleNone;
	}
	return cell;
}
- (void)toggled:(UISwitch *)sw
{
	if (sw.accessibilityIdentifier.length) { [NSUserDefaults.standardUserDefaults setBool:sw.on forKey:sw.accessibilityIdentifier]; return; }
	SetSwitch(1ull << sw.tag, sw.on);
}
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)p
{
	CMRow *item = [self rowAt:p];
	if (item.kind == ITEM_TOGGLE) return;
	if (item.kind == ITEM_PAGE)
	{
		[self.navigationController pushViewController:[[CMPageController alloc] initWithPage:item.page] animated:YES];
		return;
	}
	if (!item.code.length) { [t deselectRowAtIndexPath:p animated:YES]; return; }
	if ([item.code isEqualToString:@"ui:joincode"])	// batch 103: a code typed in
	{
		[t deselectRowAtIndexPath:p animated:YES];
		UIAlertController *ask = [UIAlertController alertControllerWithTitle:@"Join with a code"
			message:@"The code your friend's GTA Online page shows, like K7Q2-M9XD-4PWA." preferredStyle:UIAlertControllerStyleAlert];
		[ask addTextFieldWithConfigurationHandler:^(UITextField *field) {
			field.placeholder = @"XXXX-XXXX-XXXX";
			field.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
			field.autocorrectionType = UITextAutocorrectionTypeNo;
			field.spellCheckingType = UITextSpellCheckingTypeNo;
			field.returnKeyType = UIReturnKeyJoin;
		}];
		[ask addTextFieldWithConfigurationHandler:^(UITextField *field) {	// 2026-11-01
			field.placeholder = @"Password (if the session has one)";
			field.autocapitalizationType = UITextAutocapitalizationTypeNone;
			field.autocorrectionType = UITextAutocorrectionTypeNo;
			field.spellCheckingType = UITextSpellCheckingTypeNo;
		}];
		__weak UIAlertController *weakAsk = ask;
		__weak CMListController *me = self;
		[ask addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
		[ask addAction:[UIAlertAction actionWithTitle:@"Join" style:UIAlertActionStyleDefault handler:^(UIAlertAction *) {
			if (NSString *note = OnlineJoinTyped(weakAsk.textFields.firstObject.text ?: @"", weakAsk.textFields.lastObject.text ?: @""))
				me.navigationItem.prompt = note;
		}]];
		[self presentViewController:ask animated:YES completion:nil];
		return;
	}
	if ([item.code isEqualToString:@"ui:chat"])	// 2026-11-01: a message to everyone in the session
	{
		[t deselectRowAtIndexPath:p animated:YES];
		UIAlertController *ask = [UIAlertController alertControllerWithTitle:@"Chat" message:@"To everyone in the session" preferredStyle:UIAlertControllerStyleAlert];
		[ask addTextFieldWithConfigurationHandler:^(UITextField *field) {
			field.placeholder = @"Message";
			field.returnKeyType = UIReturnKeySend;
		}];
		__weak UIAlertController *weakAsk = ask;
		__weak CMListController *me = self;
		[ask addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
		[ask addAction:[UIAlertAction actionWithTitle:@"Send" style:UIAlertActionStyleDefault handler:^(UIAlertAction *) {
			compat_OnlineSendChat(weakAsk.textFields.firstObject.text.UTF8String ?: "");
			me.navigationItem.prompt = @"Sent: the game's chat box shows it";
		}]];
		[self presentViewController:ask animated:YES completion:nil];
		return;
	}
	if ([item.code isEqualToString:@"ui:password"])	// 2026-11-01: this player's sessions' password
	{
		[t deselectRowAtIndexPath:p animated:YES];
		UIAlertController *ask = [UIAlertController alertControllerWithTitle:@"Session password"
			message:@"Players joining your sessions type it. Give it to the friends you invite." preferredStyle:UIAlertControllerStyleAlert];
		[ask addTextFieldWithConfigurationHandler:^(UITextField *field) {
			field.text = @(online_password().c_str());
			field.placeholder = @"Password";
			field.autocapitalizationType = UITextAutocapitalizationTypeNone;
			field.autocorrectionType = UITextAutocorrectionTypeNo;
			field.spellCheckingType = UITextSpellCheckingTypeNo;
			field.clearButtonMode = UITextFieldViewModeWhileEditing;
		}];
		__weak UIAlertController *weakAsk = ask;
		__weak CMListController *me = self;
		void (^done)(NSString *) = ^(NSString *typed) {
			online_set_password(typed.UTF8String ?: "");
			CMListController *list = me;
			if (!list) return;
			list.navigationItem.prompt = online_password().empty() ? @"No session password: anyone with your code joins" : @"Session password set";
			list->_all = PageSections(PAGE_ONLINE);
			[list refilter];
			[list.tableView reloadData];
		};
		[ask addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
		if (!online_password().empty())
			[ask addAction:[UIAlertAction actionWithTitle:@"Remove" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *) { done(@""); }]];
		[ask addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *) { done(weakAsk.textFields.firstObject.text ?: @""); }]];
		[self presentViewController:ask animated:YES completion:nil];
		return;
	}
	if ([item.code isEqualToString:@"ui:rename"])	// game batch 170: the name others see (GTA Online's own scripts)
	{
		[t deselectRowAtIndexPath:p animated:YES];
		UIAlertController *ask = [UIAlertController alertControllerWithTitle:@"Your name"
			message:@"Over your character and in the players' lists: 3 to 16 letters." preferredStyle:UIAlertControllerStyleAlert];
		[ask addTextFieldWithConfigurationHandler:^(UITextField *field) {
			field.text = @(online_profile_name().c_str());
			field.placeholder = @"Name";
			field.autocorrectionType = UITextAutocorrectionTypeNo;
			field.spellCheckingType = UITextSpellCheckingTypeNo;
			field.clearButtonMode = UITextFieldViewModeWhileEditing;
			field.returnKeyType = UIReturnKeyDone;
		}];
		__weak UIAlertController *weakAsk = ask;
		__weak CMListController *me = self;
		[ask addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
		[ask addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *) {
			const int r = compat_OnlineSetName(online_fit_name(weakAsk.textFields.firstObject.text ?: @"").UTF8String ?: "");
			CMListController *list = me;
			if (!list) return;
			list.navigationItem.prompt = r == 0 ? @"A name needs 3 letters at least" : r == 1 ? @"That's your name already"
			                                    : [NSString stringWithFormat:@"Your name: %s", online_profile_name().c_str()];
			list->_all = PageSections(PAGE_ONLINE);
			[list refilter];
			[list.tableView reloadData];
		}]];
		[self presentViewController:ask animated:YES completion:nil];
		return;
	}
	if ([item.code isEqualToString:@"ui:guardmodel"])	// 2026-11-13 (game batch 153): a bodyguard by its model name
	{
		[t deselectRowAtIndexPath:p animated:YES];
		UIAlertController *ask = [UIAlertController alertControllerWithTitle:@"A bodyguard by model name"
			message:@"The character's model, as the Skins page lists it (an add-on's, or one a mod replaced)" preferredStyle:UIAlertControllerStyleAlert];
		[ask addTextFieldWithConfigurationHandler:^(UITextField *field) {
			field.placeholder = @"a_f_y_beach_01";
			field.autocapitalizationType = UITextAutocapitalizationTypeNone;
			field.autocorrectionType = UITextAutocorrectionTypeNo;
		}];
		__weak UIAlertController *weakAsk = ask;
		__weak CMListController *me = self;
		[ask addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
		[ask addAction:[UIAlertAction actionWithTitle:@"Hire" style:UIAlertActionStyleDefault handler:^(UIAlertAction *) {
			if (NSString *note = GuardModelTyped(weakAsk.textFields.firstObject.text ?: @"")) me.navigationItem.prompt = note;
		}]];
		[self presentViewController:ask animated:YES completion:nil];
		return;
	}
	if ([item.code hasPrefix:@"ui:place "])	// 2026-11-13 (game batch 153): a saved place: go there, rename or delete it
	{
		[t deselectRowAtIndexPath:p animated:YES];
		NSString *ident = [item.code substringFromIndex:9];
		NSDictionary *place = PlaceWithId(ident);
		__weak CMListController *me = self;
		void (^reload)(NSString *) = ^(NSString *note) {
			CMListController *list = me;
			if (!list) return;
			if (note) list.navigationItem.prompt = note;
			list->_all = PageSections(list->_page);
			[list refilter];
			[list.tableView reloadData];
		};
		if (!place) { reload(nil); return; }
		UIAlertController *menu = [UIAlertController alertControllerWithTitle:place[@"name"] message:nil preferredStyle:UIAlertControllerStyleActionSheet];
		[menu addAction:[UIAlertAction actionWithTitle:@"Go there" style:UIAlertActionStyleDefault handler:^(UIAlertAction *) {
			PlaceGo(place);
			reload([NSString stringWithFormat:@"%@: as you go back to the game", place[@"name"]]);
		}]];
		[menu addAction:[UIAlertAction actionWithTitle:@"Rename" style:UIAlertActionStyleDefault handler:^(UIAlertAction *) {
			UIAlertController *ask = [UIAlertController alertControllerWithTitle:@"Rename the place" message:nil preferredStyle:UIAlertControllerStyleAlert];
			[ask addTextFieldWithConfigurationHandler:^(UITextField *field) {
				field.text = place[@"name"];
				field.clearButtonMode = UITextFieldViewModeWhileEditing;
				field.autocapitalizationType = UITextAutocapitalizationTypeWords;
			}];
			__weak UIAlertController *weakAsk = ask;
			[ask addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
			[ask addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *) {
				NSString *typed = [weakAsk.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
				if (typed.length) PlaceChange(ident, typed);
				reload(nil);
			}]];
			[me presentViewController:ask animated:YES completion:nil];
		}]];
		[menu addAction:[UIAlertAction actionWithTitle:@"Delete" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *) {
			PlaceChange(ident, nil);
			reload([NSString stringWithFormat:@"Deleted: %@", place[@"name"]]);
		}]];
		[menu addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
		menu.popoverPresentationController.sourceView = [t cellForRowAtIndexPath:p] ?: t;	// an iPad shows it as a popover
		[self presentViewController:menu animated:YES completion:nil];
		return;
	}
	if ([item.code isEqualToString:@"ui:presetsave"] || [item.code hasPrefix:@"ui:preset "])	// 2026-11-05 (game batch 135)
	{
		[t deselectRowAtIndexPath:p animated:YES];
		const VMInfo v = VehicleMods();
		__weak CMListController *me = self;
		void (^reload)(NSString *) = ^(NSString *note) {
			CMListController *list = me;
			if (!list) return;
			if (note) list.navigationItem.prompt = note;
			list->_all = PageSections(list->_page);
			[list refilter];
			[list.tableView reloadData];
		};
		void (^askName)(NSString *, NSString *, void (^)(NSString *)) = ^(NSString *title, NSString *start, void (^done)(NSString *)) {
			UIAlertController *ask = [UIAlertController alertControllerWithTitle:title message:nil preferredStyle:UIAlertControllerStyleAlert];
			[ask addTextFieldWithConfigurationHandler:^(UITextField *field) {
				field.text = start;
				field.placeholder = @"Name";
				field.clearButtonMode = UITextFieldViewModeWhileEditing;
				field.autocapitalizationType = UITextAutocapitalizationTypeWords;
			}];
			__weak UIAlertController *weakAsk = ask;
			[ask addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
			[ask addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *) {
				NSString *typed = [weakAsk.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
				done(typed.length ? typed : start);
			}]];
			[me presentViewController:ask animated:YES completion:nil];
		};
		if ([item.code isEqualToString:@"ui:presetsave"])
		{
			if (v.preset.empty()) { reload(@"Get in a vehicle first"); return; }
			askName(@"Save as a preset", PresetDefaultName(v), ^(NSString *name) {
				PresetSave(v, name);
				reload([NSString stringWithFormat:@"Saved: %@", name]);
			});
			return;
		}
		NSString *ident = [item.code substringFromIndex:10];
		NSDictionary *preset = PresetWithId(ident);
		if (!preset) { reload(nil); return; }
		const bool spawn = [preset[@"spawn"] boolValue];
		UIAlertController *menu = [UIAlertController alertControllerWithTitle:preset[@"name"]
			message:[NSString stringWithFormat:@"A preset for the %@", preset[@"vehicle"]] preferredStyle:UIAlertControllerStyleActionSheet];
		[menu addAction:[UIAlertAction actionWithTitle:@"Put it on" style:UIAlertActionStyleDefault handler:^(UIAlertAction *) {
			PresetPutOn(preset);
			reload([NSString stringWithFormat:@"%@: on as you go back to the game", preset[@"name"]]);
		}]];
		[menu addAction:[UIAlertAction actionWithTitle:spawn ? @"Stop putting it on spawned cars" : @"Put it on every one the spawner makes"
		                                         style:UIAlertActionStyleDefault handler:^(UIAlertAction *) {
			PresetSetSpawn(ident, !spawn);
			reload(spawn ? @"Spawned cars come stock again" : [NSString stringWithFormat:@"Every %@ the spawner makes gets %@", preset[@"vehicle"], preset[@"name"]]);
		}]];
		[menu addAction:[UIAlertAction actionWithTitle:@"Rename" style:UIAlertActionStyleDefault handler:^(UIAlertAction *) {
			askName(@"Rename the preset", preset[@"name"], ^(NSString *name) { PresetRename(ident, name); reload(nil); });
		}]];
		[menu addAction:[UIAlertAction actionWithTitle:@"Delete" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *) {
			PresetDelete(ident);
			reload([NSString stringWithFormat:@"Deleted: %@", preset[@"name"]]);
		}]];
		[menu addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
		menu.popoverPresentationController.sourceView = [t cellForRowAtIndexPath:p] ?: t;	// an iPad shows it as a popover
		[self presentViewController:menu animated:YES completion:nil];
		return;
	}
	if ([item.code isEqualToString:@"ui:shareinvite"])	// the share sheet with the invite
	{
		[t deselectRowAtIndexPath:p animated:YES];
		const std::string message = online_invite_message();
		if (message.empty()) return;
		UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[@(message.c_str())] applicationActivities:nil];
		share.popoverPresentationController.sourceView = [t cellForRowAtIndexPath:p] ?: t;
		[self presentViewController:share animated:YES completion:nil];
		return;
	}
	if (JobUiAction(item.code))	// 2026-10-29: the Jobs page's settings
	{
		_all = PageSections(_page);
		[self refilter];
		[t reloadData];
		return;
	}
	NSString *note = nil;
	if (!OnlineUiAction(item.code, &note))
	{
		os_unfair_lock_lock(&s_lock);
		if (item.kind == ITEM_CHEAT) s_cheats.push_back(item.code.UTF8String);
		else s_commands.push_back(item.code.UTF8String);
		os_unfair_lock_unlock(&s_lock);
		NoteRecent(item.code);	// 2026-11-02
		if (ModPicked(item.code))	// 2026-10-29: an Upgrades pick shows as fitted at once (the game fits it when it runs again)
		{
			_all = PageSections(_page);
			[self refilter];
			[t reloadData];
			return;
		}
		bool dismissed = false;
		if (SquadPicked(item.code, &dismissed))	// batch 157: a bodyguard's own page
		{
			if (dismissed && self.navigationController.viewControllers.count > 1)
			{
				[self.navigationController popViewControllerAnimated:YES];
				return;
			}
			_all = PageSections(_page);
			[self refilter];
			[t reloadData];
			self.navigationItem.prompt = [NSString stringWithFormat:@"%@: as you go back to the game", item.title];
			return;
		}
		if (IsOutfitCode(item.code))	// 2026-11-02 (game batch 121): Next / Previous go on from it
		{
			s_outfitWorn = OutfitIndex(item.code);
			note = [NSString stringWithFormat:@"%@: on as you go back to the game", item.title];
		}
		else if ([item.code isEqualToString:@"online outfit save"] || [item.code isEqualToString:@"place save"])	// (2026-11-13: a place too)
			note = @"Saved as you go back to the game";
	}
	if (note) self.navigationItem.prompt = note;
	if (_page == PAGE_OUTFITS || _page == PAGE_NAMECOLOUR || _page == PAGE_WEAPONRULES)	// 2026-11-02: the marks of the worn outfit, the picked colour (batch 153: the weapons' ticks)
	{
		_all = PageSections(_page);
		[self refilter];
		[t reloadData];
		return;
	}
	// a checkmark for a moment: it's queued
	UITableViewCell *cell = [t cellForRowAtIndexPath:p];
	cell.accessoryType = UITableViewCellAccessoryCheckmark;
	[t deselectRowAtIndexPath:p animated:YES];
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 900 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
		if ([[t cellForRowAtIndexPath:p] isEqual:cell]) cell.accessoryType = UITableViewCellAccessoryNone;
	});
}
@end

@implementation CMPageController
{
	UIScrollView *_bar;
	NSArray<NSString *> *_names;
	NSMutableArray<UIButton *> *_buttons;
	bool _chosen;	// a tag was picked (by the player, or the default once)
}
- (instancetype)initWithPage:(int)page
{
	if ((self = [super initWithNibName:nil bundle:nil]))
	{
		_list = [[CMListController alloc] initWithPage:page];
		UINavigationItem *own = _list.navigationItem;	// (not a child yet: the list's own, as it set it up)
		self.title = _list.title;
		self.navigationItem.rightBarButtonItems = own.rightBarButtonItems;	// Done, and (2026-11-13) the size and see-through
		self.navigationItem.searchController = own.searchController;
		self.navigationItem.hidesSearchBarWhenScrolling = own.hidesSearchBarWhenScrolling;
		self.definesPresentationContext = YES;
		_buttons = [NSMutableArray array];
	}
	return self;
}
- (void)viewDidLoad
{
	[super viewDidLoad];
	self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
	_bar = [UIScrollView new];
	_bar.showsHorizontalScrollIndicator = NO;
	_bar.alwaysBounceHorizontal = YES;
	[self.view addSubview:_bar];
	[self addChildViewController:_list];
	[self.view addSubview:_list.view];
	[_list didMoveToParentViewController:self];
	[self chipsChanged];
}
- (void)viewDidLayoutSubviews
{
	[super viewDidLayoutSubviews];
	const CGRect b = self.view.bounds;
	const CGFloat top = self.view.safeAreaInsets.top, h = _names.count ? 48 : 0;
	_bar.frame = CGRectMake(0, top, b.size.width, h);
	CGFloat x = MAX(self.view.safeAreaInsets.left, 12);
	for (UIButton *button in _buttons)
	{
		[button sizeToFit];
		button.frame = CGRectMake(x, 8, button.bounds.size.width, 32);
		x += button.bounds.size.width + 8;
	}
	_bar.contentSize = CGSizeMake(x + 4, h);
	_list.view.frame = CGRectMake(0, top + h, b.size.width, b.size.height - top - h);
}
// The tags the list has now: buttons again if they changed; the default picked once (Favourites, Recently used, else the
// first group), and again if the one shown went (the last favourite unstarred)
- (void)chipsChanged
{
	if (!_bar) return;	// (before the view: viewDidLoad does it)
	NSArray<NSString *> *names = [_list chipNames];
	if (![names isEqualToArray:_names ?: @[]])
	{
		_names = names;
		for (UIButton *button in _buttons) [button removeFromSuperview];
		[_buttons removeAllObjects];
		for (NSString *name in names)
		{
			UIButtonConfiguration *cfg = [UIButtonConfiguration filledButtonConfiguration];
			cfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
			cfg.contentInsets = NSDirectionalEdgeInsetsMake(6, 14, 6, 14);
			cfg.title = name;
			cfg.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *a) {
				NSMutableDictionary *m = [a mutableCopy];
				m[NSFontAttributeName] = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
				return m;
			};
			__weak CMPageController *me = self;
			UIButton *button = [UIButton buttonWithConfiguration:cfg primaryAction:[UIAction actionWithHandler:^(UIAction *) {
				CMPageController *page = me;
				if (!page) return;
				page->_chosen = true;
				page.list.chip = name;
				[page rememberChip];	// batch 157
				[page styleChips];
			}]];
			[_bar addSubview:button];
			[_buttons addObject:button];
		}
		[self.view setNeedsLayout];
	}
	if (names.count && (!_chosen || ![names containsObject:_list.chip ?: @""]))
	{
		_chosen = true;
		NSString *pick = names.firstObject;	// in the page's order: Favourites, Recently used, Add-ons, the groups
		// batch 157: the tag this page showed last time, if it's still there
		NSString *last = [NSUserDefaults.standardUserDefaults dictionaryForKey:@"trainerChips"][@(_list.page).stringValue];
		if ([last isKindOfClass:NSString.class] && [names containsObject:last]) pick = last;
		_list.chip = pick;	// (refilters: back here with the same names)
	}
	[self styleChips];
}
- (void)styleChips
{
	for (NSUInteger i = 0; i < _buttons.count; i++)
	{
		const bool on = [_names[i] isEqualToString:_list.chip ?: @""];
		UIButtonConfiguration *cfg = _buttons[i].configuration;
		cfg.background.backgroundColor = on ? [UIColor colorWithWhite:0.93 alpha:1] : [UIColor colorWithWhite:0.22 alpha:1];
		cfg.baseForegroundColor = on ? UIColor.blackColor : UIColor.whiteColor;
		_buttons[i].configuration = cfg;
	}
}
- (bool)stepChip:(int)d	// a controller's LB / RB; false without tags
{
	if (!_names.count) return false;
	NSInteger i = (NSInteger)[_names indexOfObject:_list.chip ?: @""];
	i = i == NSNotFound ? 0 : (i + d + (NSInteger)_names.count) % (NSInteger)_names.count;
	_chosen = true;
	_list.chip = _names[i];
	[self rememberChip];	// batch 157
	[self styleChips];
	if (i < (NSInteger)_buttons.count) [_bar scrollRectToVisible:CGRectInset(_buttons[i].frame, -24, 0) animated:YES];
	return true;
}
- (void)rememberChip	// batch 157: the tag picked, per page (the main pages only: a game list's page numbers stay put)
{
	if (_list.page >= PAGE_COUNT || !_list.chip) return;
	NSMutableDictionary *d = [([NSUserDefaults.standardUserDefaults dictionaryForKey:@"trainerChips"] ?: @{}) mutableCopy];
	d[@(_list.page).stringValue] = _list.chip;
	[NSUserDefaults.standardUserDefaults setObject:d forKey:@"trainerChips"];
}
@end

// The sidebar's categories: the first page's (the main menu's) pages, Work and Jobs with them in GTA Online; then
// (2026-11-03) an add-on's (modhost.h: the ScriptHook add-on's Add-ons), as kAddonPage + its number
static const int kAddonPage = 100000;
static NSArray<CMRow *> *TrainerCategories()
{
	NSMutableArray<CMRow *> *out = [NSMutableArray array];
	for (const Section &sec : kPages[PAGE_ROOT].sections)
		for (const Item &item : sec.items)
			if (item.kind == ITEM_PAGE && !(Gta6Playing() && Gta6HidesItem(item)) && !OnlineHidesItem(item))	// 2026-11-08; game batch 172
			{
				CMRow *row = RowFrom(item);
				if (const char *online = OnlineDetail(item)) row.detail = @(online);	// game batch 172
				if (item.page == PAGE_SPAWN) row.title = @"Spawn";	// (the sidebar's width)
				[out addObject:row];
				if (item.page == PAGE_ONLINE && compat_OnlineMode() != 0)
				{
					[out addObject:RowFrom(Item{ "Work", "Jobs in free roam", ITEM_PAGE, NULL, 0, PAGE_WORK, "briefcase.fill" })];
					[out addObject:RowFrom(Item{ "Jobs", "Races, deathmatches, missions", ITEM_PAGE, NULL, 0, PAGE_JOBS, "flag.checkered" })];
				}
				else if (item.page == PAGE_ONLINE && compat_OnlineFreemode())	// game batch 160: Rockstar's own GTA Online (its jobs: the phone's)
					[out addObject:RowFrom(Item{ "Work", "Jobs in free roam", ITEM_PAGE, NULL, 0, PAGE_WORK, "briefcase.fill" })];
			}
	for (NSUInteger i = 0, n = compat_OnlineFreemode() ? 0 : modhost_trainer_count(); i < n; i++)	// game batch 173: no mods in GTA Online
	{
		CMRow *row = [CMRow new];
		row.title = modhost_trainer_title(i);
		row.symbol = modhost_trainer_symbol(i);
		row.kind = ITEM_PAGE;
		row.page = kAddonPage + (int)i;
		[out addObject:row];
	}
	return out;
}
// A category's page: the trainer's own, or the add-on's view controller
static UIViewController *CategoryPage(int page)
{
	if (page >= kAddonPage)
		if (UIViewController *vc = modhost_trainer_make((NSUInteger)(page - kAddonPage))) return vc;
	return [[CMPageController alloc] initWithPage:page >= kAddonPage ? PAGE_ROOT : page];
}

@implementation CMTrainerController
{
	UITableView *_side;
	CMNavController *_nav;
	NSArray<CMRow *> *_categories;
	NSInteger _selected;
	int _openPage;
	UIView *_content;	// 2026-11-13 (game batch 153): the sidebar and the page, sized and see-through as set (TrainerScale, TrainerOpacity)
	bool _reopening;	// game batch 161: dismissed to be shown again (the dressing room), not closed
}
- (instancetype)initWithPage:(int)page	// PAGE_ROOT: the category last open
{
	if ((self = [super initWithNibName:nil bundle:nil]))
	{
		_categories = TrainerCategories();
		_openPage = page;
		NSInteger at = -1;
		// game batch 161: the dressing room's Clothes page under the GTA Online page, where it's opened from
		const int want = IsClothesPage(page) && compat_OnlineFreemode() ? PAGE_ONLINE
		                 : page == PAGE_ROOT ? (int)[NSUserDefaults.standardUserDefaults integerForKey:@"trainerCategory"] : page;
		for (NSUInteger i = 0; i < _categories.count; i++)
			if (_categories[i].page == want) at = (NSInteger)i;
		_selected = at >= 0 ? at : 0;
		self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
		self.preferredContentSize = CGSizeMake(1000, 720);	// an iPad's sheet (a phone's is the screen)
	}
	return self;
}
- (void)viewDidLoad
{
	[super viewDidLoad];
	const bool over = self.modalPresentationStyle == UIModalPresentationOverFullScreen;	// 2026-11-13: over the game (TrainerOverGame)
	self.view.backgroundColor = over ? UIColor.clearColor : UIColor.systemBackgroundColor;
	_content = [UIView new];
	_content.backgroundColor = UIColor.systemBackgroundColor;
	_content.clipsToBounds = YES;
	[self.view addSubview:_content];
	if (over)	// a tap beside it closes it
	{
		UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tappedBeside:)];
		tap.cancelsTouchesInView = NO;
		[self.view addGestureRecognizer:tap];
	}
	[NSNotificationCenter.defaultCenter addObserver:self selector:@selector(displayChanged) name:kTrainerDisplayChanged object:nil];
	_side = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
	_side.dataSource = self;
	_side.delegate = self;
	_side.backgroundColor = UIColor.secondarySystemBackgroundColor;
	_side.separatorStyle = UITableViewCellSeparatorStyleNone;
	_side.rowHeight = 44;
	[_content addSubview:_side];
	UIViewController *first = CategoryPage(_categories.count ? _categories[_selected].page : PAGE_ROOT);
	_nav = [[CMNavController alloc] initWithRootViewController:first];
	if (_openPage != PAGE_ROOT && (!_categories.count || _categories[_selected].page != _openPage))
		[_nav pushViewController:[[CMPageController alloc] initWithPage:_openPage] animated:NO];	// (a page that's no category)
	[self addChildViewController:_nav];
	[_content addSubview:_nav.view];
	[_nav didMoveToParentViewController:self];
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
// 2026-11-13 (game batch 153): where the sidebar and the page go. The sheet as before (a phone's whole screen, an iPad's
// 1000 x 720), or over the game: that size times the Size, at the right on a phone (the game shows on the left), centred
// on an iPad.
- (CGRect)contentRect
{
	const CGRect b = self.view.bounds;
	if (self.modalPresentationStyle != UIModalPresentationOverFullScreen) return b;
	if (s_dressing)	// game batch 161: the dressing room's panel, the whole height at the right
	{
		const CGFloat w = round(b.size.width * kDressShare);
		return CGRectMake(b.size.width - w - MAX(8, self.view.safeAreaInsets.right), 8, w, b.size.height - 16);
	}
	const bool pad = self.traitCollection.userInterfaceIdiom == UIUserInterfaceIdiomPad;
	const CGSize full = pad ? CGSizeMake(MIN(1000, b.size.width - 80), MIN(720, b.size.height - 80)) : b.size;
	const double scale = TrainerScale();
	const CGSize s = CGSizeMake(round(full.width * scale), round(full.height * scale));
	if (pad || scale > 0.99) return CGRectMake(round((b.size.width - s.width) / 2), round((b.size.height - s.height) / 2), s.width, s.height);
	return CGRectMake(b.size.width - s.width - MAX(12, self.view.safeAreaInsets.right), round((b.size.height - s.height) / 2), s.width, s.height);
}
- (void)tappedBeside:(UITapGestureRecognizer *)tap
{
	if (!CGRectContainsPoint(_content.frame, [tap locationInView:self.view])) [self dismissViewControllerAnimated:YES completion:nil];
}
// The Size or See-through changed: laid out again; from the sheet to over the game or back, opened again as that
- (void)displayChanged
{
	if (TrainerOverGame() != (self.modalPresentationStyle == UIModalPresentationOverFullScreen) && self.presentingViewController)
	{
		UIViewController *presenter = self.presentingViewController;
		const int page = _categories.count ? _categories[_selected].page : PAGE_ROOT;
		[self dismissViewControllerAnimated:NO completion:^{
			CMTrainerController *again = [[CMTrainerController alloc] initWithPage:page];
			again.modalPresentationStyle = TrainerOverGame() ? UIModalPresentationOverFullScreen : UIModalPresentationFormSheet;
			[presenter presentViewController:again animated:NO completion:nil];
		}];
		return;
	}
	[self.view setNeedsLayout];
}
// game batch 161: the dressing room on (a Clothes page in GTA Online's own scripts) or off; opened again over the game, or as
// the sheet, when that changes how it's shown
- (void)setDressing:(bool)on page:(int)page
{
	if (on == s_dressing) return;
	s_dressing = on;
	char cmd[48];
	snprintf(cmd, sizeof(cmd), on ? "online dress on %.2f" : "online dress off", kDressShare);
	compat_TrainerQueueCommand(cmd);
	if (TrainerOverGame() != (self.modalPresentationStyle == UIModalPresentationOverFullScreen) && self.presentingViewController)
	{
		UIViewController *presenter = self.presentingViewController;
		_reopening = true;
		[self dismissViewControllerAnimated:NO completion:^{
			CMTrainerController *again = [[CMTrainerController alloc] initWithPage:page];
			again.modalPresentationStyle = TrainerOverGame() ? UIModalPresentationOverFullScreen : UIModalPresentationFormSheet;
			[presenter presentViewController:again animated:NO completion:nil];
		}];
		return;
	}
	[self.view setNeedsLayout];
}
- (void)viewDidDisappear:(BOOL)animated
{
	[super viewDidDisappear:animated];
	if (self.isBeingDismissed && !_reopening && s_dressing)	// closed while dressing: the character back where it was
	{
		s_dressing = false;
		compat_TrainerQueueCommand("online dress off");
	}
}
- (bool)narrow { return _content.bounds.size.width < 700; }	// a phone upright: the sidebar's symbols alone
- (void)viewDidLayoutSubviews
{
	[super viewDidLayoutSubviews];
	const bool over = self.modalPresentationStyle == UIModalPresentationOverFullScreen;
	const CGRect r = [self contentRect];
	_content.frame = r;
	_content.alpha = over ? TrainerOpacity() : 1;
	_content.layer.cornerRadius = over && !CGRectEqualToRect(r, self.view.bounds) ? 14 : 0;
	const CGRect b = _content.bounds;
	const CGFloat w = (self.narrow ? 60 : 212) + MAX(0, self.view.safeAreaInsets.left - r.origin.x);
	_side.frame = CGRectMake(0, 0, w, b.size.height);
	_side.contentInset = UIEdgeInsetsMake(8, 0, 8, 0);
	_nav.view.frame = CGRectMake(w, 0, b.size.width - w, b.size.height);
	[_side reloadData];
	[_side selectRowAtIndexPath:[NSIndexPath indexPathForRow:_selected inSection:0] animated:NO scrollPosition:UITableViewScrollPositionNone];
}
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s { return (NSInteger)_categories.count; }
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)p
{
	UITableViewCell *cell = [t dequeueReusableCellWithIdentifier:@"side"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"side"];
	CMRow *row = _categories[p.row];
	UIListContentConfiguration *c = [UIListContentConfiguration sidebarCellConfiguration];
	c.text = self.narrow ? nil : row.title;
	c.textProperties.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
	if (row.symbol) c.image = [UIImage systemImageNamed:row.symbol];
	c.imageProperties.tintColor = UIColor.whiteColor;
	c.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, self.narrow ? 18 : 14 + MAX(0, self.view.safeAreaInsets.left - _content.frame.origin.x), 0, 8);
	cell.contentConfiguration = c;
	UIBackgroundConfiguration *bg = [UIBackgroundConfiguration listSidebarCellConfiguration];
	cell.backgroundConfiguration = bg;
	cell.backgroundColor = UIColor.clearColor;
	return cell;
}
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)p { [self showCategory:p.row]; }
- (void)showCategory:(NSInteger)i
{
	if (i < 0 || i >= (NSInteger)_categories.count) return;
	_selected = i;
	[NSUserDefaults.standardUserDefaults setInteger:_categories[i].page forKey:@"trainerCategory"];
	[_nav setViewControllers:@[CategoryPage(_categories[i].page)] animated:NO];
	[_side selectRowAtIndexPath:[NSIndexPath indexPathForRow:i inSection:0] animated:YES scrollPosition:UITableViewScrollPositionNone];
}
- (void)stepCategory:(int)d	// a controller's LT / RT
{
	if (!_categories.count) return;
	[self showCategory:(_selected + d + (NSInteger)_categories.count) % (NSInteger)_categories.count];
	[_side scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:_selected inSection:0] atScrollPosition:UITableViewScrollPositionNone animated:YES];
}
@end

// The touch harness (tools/touchharness trainer=<dir>): page N as the menu shows it (the sidebar, the page beside it),
// nil past the last page
UIViewController *cheatmenu_page(int page)
{
	if (page < 0 || page >= PAGE_COUNT) return nil;
	return [[CMTrainerController alloc] initWithPage:page];
}

// batch 157: at a page of its own (the touch controls' Interaction button, the game's M / View held: compat_TrainerOpenPage)
void cheatmenu_present_page(UIView *from, int page)
{
	UIViewController *top = from.window.rootViewController;
	while (top.presentedViewController) top = top.presentedViewController;
	if (!top || [top isKindOfClass:UINavigationController.class] || [top isKindOfClass:CMTrainerController.class] ||
	    [top isKindOfClass:UIAlertController.class]) return;	// open already
	CMTrainerController *trainer = [[CMTrainerController alloc] initWithPage:page];
	trainer.modalPresentationStyle = TrainerOverGame() ? UIModalPresentationOverFullScreen : UIModalPresentationFormSheet;
	[top presentViewController:trainer animated:YES completion:nil];
}
// From the overlay's "Trainer" button: over whatever view controller is on top
void cheatmenu_present(UIView *from)
{
	UIViewController *top = from.window.rootViewController;
	while (top.presentedViewController) top = top.presentedViewController;
	if (!top || [top isKindOfClass:UINavigationController.class] || [top isKindOfClass:CMTrainerController.class]) return;	// already open
	CMTrainerController *trainer = [[CMTrainerController alloc] initWithPage:PAGE_ROOT];	// 2026-11-02: the sidebar, the last category
	// 2026-11-13 (game batch 153): a smaller or see-through one over the game, the sheet otherwise
	trainer.modalPresentationStyle = TrainerOverGame() ? UIModalPresentationOverFullScreen : UIModalPresentationFormSheet;
	[top presentViewController:trainer animated:YES completion:nil];
}
#include "creator_ios.mm"	// 2026-10-29: the GTA Online character creator, over the game
#else
#include "cheatmenu_mac.mm"	// the Mac's panel over the game window
#endif

// batch 157: the trainer at a page, from the game (macport_interact.cpp: M, or a controller's View held, opens the
// Interaction page); its own thread, the main thread's UI
extern "C" __attribute__((visibility("default"))) void compat_TrainerOpenPage(int page)
{
	if (page < 0 || page >= PAGE_COUNT) return;
	dispatch_async(dispatch_get_main_queue(), ^{
#if TARGET_OS_IPHONE
		UIWindow *window = nil;
		for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)
			if ([scene isKindOfClass:UIWindowScene.class])
				for (UIWindow *w in ((UIWindowScene *)scene).windows)
					if (w.isKeyWindow || !window) window = w;
		if (UIView *root = window.rootViewController.view) cheatmenu_present_page(root, page);
#else
		if (!macwin_trainer_open()) macwin_trainer_toggle();
		if (macwin_trainer_open()) [s_panel openPage:page];
#endif
	});
}

#if TARGET_OS_IPHONE
// Batch 165 (a tester, 22 Nov: "the prompt to enter a character name in the original character creator, it doesn't bring
// up a keyboard"): the game's own text box (frontend TextInputBox.cpp, the PC's DISPLAY_ONSCREEN_KEYBOARD: the creator's
// name, a crew's or a job's, cheats typed on the phone...) only takes typed keys, and a phone has none. On iOS the box asks
// here: an alert with the box's prompt and text in a field, the system keyboard up. OK gives the text to the box, which
// takes it as if Enter were pressed (compat_GameTextResult); Cancel cancels the box; the box closed by the game takes the
// alert away (compat_GameTextClose). The game calls these from its own thread; the alert is the main thread's.
static std::atomic<int> s_gameTextState{0};	// 0 none, 1 asked, 2 answered (s_gameText), 3 cancelled
static std::string s_gameText;
static __weak UIAlertController *s_gameTextAsk;
extern "C" __attribute__((visibility("default"))) void compat_GameTextAsk(const char *prompt, const char *initial, int maxLength, int password)
{
	NSString *title = [NSString stringWithUTF8String:prompt ? prompt : ""] ?: @"";
	NSString *value = [NSString stringWithUTF8String:initial ? initial : ""] ?: @"";
	const NSUInteger most = maxLength > 0 ? (NSUInteger)maxLength : 64;
	const bool secure = password != 0;
	s_gameTextState = 1;
	dispatch_async(dispatch_get_main_queue(), ^{
		if (s_gameTextState != 1) return;	// the box closed again already
		UIWindow *window = nil;
		for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)
			if ([scene isKindOfClass:UIWindowScene.class])
				for (UIWindow *w in ((UIWindowScene *)scene).windows)
					if (w.isKeyWindow || !window) window = w;
		UIViewController *top = window.rootViewController;
		while (top.presentedViewController) top = top.presentedViewController;
		if (!top) return;	// the box stays: a hardware keyboard can still type into it
		UIAlertController *ask = [UIAlertController alertControllerWithTitle:title.length ? title : @"Enter text" message:nil
		                                                      preferredStyle:UIAlertControllerStyleAlert];
		[ask addTextFieldWithConfigurationHandler:^(UITextField *field) {
			field.text = value;
			field.secureTextEntry = secure;
			field.clearButtonMode = UITextFieldViewModeWhileEditing;
			field.returnKeyType = UIReturnKeyDone;
			field.autocorrectionType = UITextAutocorrectionTypeNo;
		}];
		__weak UIAlertController *weakAsk = ask;
		[ask addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(UIAlertAction *) {
			if (s_gameTextState == 1) s_gameTextState = 3;
		}]];
		[ask addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction *) {
			NSString *text = weakAsk.textFields.firstObject.text ?: @"";
			if (text.length > most)	// whole characters (emoji, accents) at the box's length
				text = [text substringWithRange:[text rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, most)]];
			if (s_gameTextState != 1) return;
			s_gameText = text.UTF8String ?: "";
			s_gameTextState = 2;
		}]];
		s_gameTextAsk = ask;
		[top presentViewController:ask animated:YES completion:nil];
	});
}
// 1 = answered (the text in out), -1 = cancelled, 0 = still asking, -2 = nothing asked
extern "C" __attribute__((visibility("default"))) int compat_GameTextResult(char *out, int size)
{
	const int state = s_gameTextState;
	if (state == 2)
	{
		if (out && size > 0) strlcpy(out, s_gameText.c_str(), (size_t)size);
		s_gameTextState = 0;
		return 1;
	}
	if (state == 3)
	{
		s_gameTextState = 0;
		return -1;
	}
	return state == 1 ? 0 : -2;
}
extern "C" __attribute__((visibility("default"))) void compat_GameTextClose()
{
	if (s_gameTextState != 1) return;
	s_gameTextState = 0;
	dispatch_async(dispatch_get_main_queue(), ^{
		UIAlertController *ask = s_gameTextAsk;
		if (ask && ask.presentingViewController) [ask.presentingViewController dismissViewControllerAnimated:YES completion:nil];
	});
}
#endif

// Batch 157 (2026-11-19, a tester: a password session listed without its lock, then "Failed to join: ... Incorrect or
// missing password"): the host's game turned this join away for its password (none given, or a wrong one). The password
// is asked for here and the join goes again with it ("online join", as Join with a code does), whatever the list said.
// The game calls this from its own thread; the prompt is the main thread's.
extern "C" __attribute__((visibility("default"))) void compat_OnlineAskJoinPassword(const char *target)
{
	if (!target || !target[0]) return;
	const std::string join = std::string("online join ") + target;
	const bool hadOne = online_joined_with_password();
	NSString *title = @"This session has a password";
	NSString *message = hadOne ? @"The host's game says the password was wrong. Type it again: the host gives it to the players they invite."
	                           : @"The host's game asks for a password to join. The host gives it to the players they invite.";
	// the community server's own session never has one: a game from before 13 Nov hosting it asks for its player's own
	std::string code = p2p_target_code(target), room = p2p_server_room();
	code.erase(std::remove(code.begin(), code.end(), '-'), code.end());
	const bool serversOwn = !code.empty() && code == room;
	if (serversOwn)
	{
		dispatch_async(dispatch_get_main_queue(), ^{
			compat_TrainerQueueCommand("online notice The server's public session is hosted by a game from before 13 Nov that asks for its own password. Join again once its host changes, or ask them to update.");
		});
		return;
	}
#if !TARGET_OS_IPHONE
	// batch 158, Mac tests of two games: MACPORT_ONLINE_RETRY_PASSWORD answers the prompt (a modal alert would stop the run)
	if (const char *retry = getenv("MACPORT_ONLINE_RETRY_PASSWORD"))
	{
		fprintf(stderr, "[compat] join password asked (%s): retrying with the test's\n", hadOne ? "a wrong one before" : "none given");
		online_set_join_password(retry);
		compat_TrainerQueueCommand(join.c_str());
		return;
	}
#endif
	dispatch_async(dispatch_get_main_queue(), ^{
#if TARGET_OS_IPHONE
		UIWindow *window = nil;
		for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)
			if ([scene isKindOfClass:UIWindowScene.class])
				for (UIWindow *w in ((UIWindowScene *)scene).windows)
					if (w.isKeyWindow || !window) window = w;
		UIViewController *top = window.rootViewController;
		while (top.presentedViewController) top = top.presentedViewController;
		if (!top || [top isKindOfClass:UIAlertController.class]) return;
		UIAlertController *ask = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
		[ask addTextFieldWithConfigurationHandler:^(UITextField *field) {
			field.placeholder = @"Password";
			field.autocorrectionType = UITextAutocorrectionTypeNo;
			field.spellCheckingType = UITextSpellCheckingTypeNo;
			field.autocapitalizationType = UITextAutocapitalizationTypeNone;
		}];
		__weak UIAlertController *weakAsk = ask;
		[ask addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
		[ask addAction:[UIAlertAction actionWithTitle:@"Join" style:UIAlertActionStyleDefault handler:^(UIAlertAction *) {
			online_set_join_password(weakAsk.textFields.firstObject.text.UTF8String ?: "");
			compat_TrainerQueueCommand(join.c_str());
		}]];
		[top presentViewController:ask animated:YES completion:nil];
#else
		NSAlert *ask = [NSAlert new];
		ask.messageText = title;
		ask.informativeText = message;
		NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 240, 24)];
		field.placeholderString = @"Password";
		ask.accessoryView = field;
		[ask addButtonWithTitle:@"Join"];
		[ask addButtonWithTitle:@"Cancel"];
		ask.window.initialFirstResponder = field;
		if ([ask runModal] == NSAlertFirstButtonReturn)
		{
			online_set_join_password(field.stringValue.UTF8String ?: "");
			compat_TrainerQueueCommand(join.c_str());
		}
#endif
	});
}
