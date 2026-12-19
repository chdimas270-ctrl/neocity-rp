// GTA Online's jobs in the sandbox (2026-10-29, game batch 101: macport_jobs.cpp; libgtacompat jobs.mm). The game reads
// a job's file (the 2014 job library's JSON, in the Business pack) and libgtacompat turns it into this: what the game's
// own job scripts would have loaded into their globals, only the parts the sandbox's races, deathmatches, survivals and
// contact missions use.
#pragma once

#define MPJ_POINTS 100
#define MPJ_PEDS 96
#define MPJ_VEHICLES 64
#define MPJ_OBJECTS 48
#define MPJ_GOTOS 24
#define MPJ_PICKUPS 64
#define MPJ_RULES 24

typedef struct MacportJobPoint { float x, y, z, heading; } MacportJobPoint;

// A ped, vehicle, object, pickup or go-to location the job places
typedef struct MacportJobEntity {
	float x, y, z, heading;
	unsigned model;			// pickups: the pickup type
	unsigned weapon;		// peds (0: none)
	int colour;				// vehicles: the primary colour (-1: the model's own)
	int priority;			// team 0's objective: its rule's number (-1: not an objective)
	int rule;				// ... what to do with it: 1 collect (deliver), 2 kill / destroy, 3 protect, 4 go to / get in,
							// 12 kill, 13 hack (objects; batch 107: heists' go-to places too)
	float radius;			// go-to locations: how close counts (batch 107: a hack's too)
	int value;				// batch 107, heists: the cash collecting it adds to the take
	// batch 108, heists (compat heists.mm)
	int calm;				// peds: armed but calm until the crew comes into the heist's alert place (or hurts one)
	int hostage;			// peds: hands up when the crew comes into the hostages' place, kept so by aiming at them
	int inVehicle;			// peds: driving that vehicle of the job's (-1: on foot)
	int locked;				// vehicles: locked until the objective with the disguise is done
	int invincible;			// vehicles: can't be destroyed (an armored van with the cash in it)
} MacportJobEntity;

// A contact mission's objective, by its number (the entities' priority)
typedef struct MacportJobRule {
	char text[160];			// "Take out the ~r~professionals.~s~" (the game's colour codes kept)
	char deliver[160];		// once collected: "Deliver the ~g~documents~s~ to ~y~Madrazo's house.~s~"
	char target[48];		// the target's name for its blip ("Professional")
	float dropX, dropY, dropZ, dropRadius;	// a delivery's drop-off (radius 0: none)
	// batch 107, heists (compat heists.mm)
	int alarm;				// the crew's wanted level when this objective starts (0: none)
	int escape;				// done once nobody in the crew is wanted ("Lose the cops")
	float hold;				// a hack's seconds by it (0: 5)
	char holdLabel[16];		// ... its bar's name ("DRILLING"; "": "HACKING")
	unsigned door;			// a door of the map's (its model) turned open when this objective is done (0: none)
	float doorX, doorY, doorZ, doorTurn;	// ... the one nearest here, turned this many degrees
	int blast;				// a charge going off (no harm) when this objective is done: here, or (all 0) where it was held
	float blastX, blastY, blastZ;
	// batch 108: how its cash is taken (heists.mm "grab", "stacks"): 0 walked over, 1 knelt at a pile and grabbed a handful
	// a tap, 2 a bag picked up; the handfuls a pile holds (its value shared out among them)
	int grab;
	int stacks;
	// batch 108: the door's own headings (heists.mm "closed", "open"): kept shut until this objective is done, then
	// opened (doorTurn is used without them; the Paleto bank's vault door stands open in free roam)
	int doorShut;
	float doorClosed, doorOpen;
	// batch 108 (the user's heists of 2026-10-31):
	int sticky;				// a sticky bomb of the crew's set off within stickyRadius of here does it (a vault door)
	float stickyX, stickyY, stickyZ, stickyRadius;
	int stickyVehicle;		// ... here is that vehicle of the job's own place (its offset): a van's back doors (-1: the world)
	int vehicleDoors;		// a vehicle of the job's whose back doors open when this objective is done (-1: none)
	int warp;				// its go-to place takes whoever steps in to warpX.. (from this objective on, while the job runs)
	float warpX, warpY, warpZ, warpHeading;
	int anyVehicle;			// get in: any vehicle does
	int explode;			// a vehicle of the job's blown up when this objective starts (-1: none)
	unsigned outfit;		// its go-to place puts each player into this model (a disguise); done when the whole crew is
	int landed;				// its go-to place reached on foot or in a vehicle standing (not in the air)
	int follow;				// a vehicle of the job's to stay with (a convoy) for followSeconds (straying ends it too; -1: none)
	float followSeconds;
	int away;				// a vehicle of the job's to get away from, beyond awayRadius (-1: none)
	float awayRadius;
	int convoyGo;			// the convoy sets off when this objective starts
	int release;			// the hostages' control ends when this objective starts
	int take;				// cash added to the take when it's done (a van delivered)
	int alertGo;			// the calm guards turn on the crew when this objective starts (the FIB building's alarm)
	// batch 109 (the user's FIB building: "use the staircase and manually go down to that floor while fighting off all the
	// fib agents"): where a crew member who dies during this objective comes back (heists.mm "respawn": a floor of the
	// building, not a step beside where they fell, 200 m up); 0: as before
	int respawn;
	float respawnX, respawnY, respawnZ, respawnHeading;
} MacportJobRule;

// batch 108, heists: a door of the map's unlocked while it runs (a bank's front doors)
typedef struct MacportJobDoor { unsigned model; float x, y, z; } MacportJobDoor;
// batch 108, heists: a vehicle an objective again (get back in the getaway car): its place in vehicle[], the objective
typedef struct MacportJobAgain { int vehicle, priority; } MacportJobAgain;

typedef struct MacportJob {
	int type, subtype;		// type: 0 mission, 1 deathmatch, 2 race, 3 survival
	char name[64];
	MacportJobPoint start;	// where the team starts (gen.start when the job gives none)
	int minPlayers, maxPlayers;
	// races
	int raceType;			// 0/1 land laps / point to point, 2/3 sea, 4/5 air, 12 off-road, 13 bikes and cycles
	int laps;				// the creator's laps (point to point: 0)
	int defaultClass;		// the vehicle class the race was made for (Compacts 0 ... Super 7, Bikes 8, Off-Road 9, Cycles 13)
	int checkpoints;
	MacportJobPoint checkpoint[MPJ_POINTS];
	int grid;
	MacportJobPoint gridSlot[16];
	// deathmatches: where players spawn
	int spawns;
	MacportJobPoint spawn[MPJ_POINTS];
	// survivals: the enemies' spawn points (with their models and guns); missions: the peds
	int peds;
	MacportJobEntity ped[MPJ_PEDS];
	int vehicles;
	MacportJobEntity vehicle[MPJ_VEHICLES];
	int objects;
	MacportJobEntity object[MPJ_OBJECTS];
	int gotos;
	MacportJobEntity go[MPJ_GOTOS];
	int pickups;
	MacportJobEntity pickup[MPJ_PICKUPS];
	int rules;
	MacportJobRule rule[MPJ_RULES];
	float areaRadius;		// survivals: the fight's reach from the start
	int heist;				// batch 107: a heist (compat heists.mm): wanted levels on, a take shared out at the end
	char description[256];
	int unlocks;			// batch 108, heists: doors unlocked while it runs
	MacportJobDoor unlock[8];
	int agains;				// ... vehicles to get in again at a later objective
	MacportJobAgain again[MPJ_RULES];
	float alertX, alertY, alertZ, alertRadius;	// calm peds turn hostile once the crew comes in here (radius 0: never by place)
	float hostX, hostY, hostZ, hostRadius;		// hostages: their place; hands up when the crew comes in (radius 0: none)
	float hostControl;		// ... seconds without anyone aiming at them before they break (0: they don't)
	int hostAlarm;			// ... the crew's wanted level then
	int convoys;			// vehicles of the job's driving in a convoy, the lead first
	int convoy[8];
	float convoyX, convoyY, convoyZ, convoySpeed;	// ... where it drives, how fast (m/s)
	int parachute;			// the crew gets a parachute (the FIB job's roof)
	// batch 115 (testers on the Fleeca Job: "if we die then we respawn and lose the cops and do the heist very easily and
	// money is also not lost"; "if we destroy the getaway car then still game asks to get into that car"): heists.mm
	int lives;				// the crew's lives, per member at the start (shared; a death with none left fails it); 0: no limit
	int dropPercent;		// the share of the take dropped where a crew member died (any of the crew picks it up again)
	int getawayFail;		// the getaway vehicle lost (wrecked, sunk) fails the heist; 0: any vehicle does instead
} MacportJob;

#ifdef __cplusplus
extern "C" {
#endif
// A job's file (UTF-8 JSON) into *out; 1 if it read
int compat_JobParse(const char *json, unsigned length, MacportJob *out);
// The job under way, for the trainer's Jobs page ("" none, else its name)
void compat_JobSetStatus(const char *status);
// batch 107: a heist by its id (a built-in one's, or a file's in Documents/Rockstar Games/GTA V/Online/heists) into *out
// as a mission (heist 1); 1 if it read
int compat_HeistLoad(const char *id, MacportJob *out);
#ifdef __cplusplus
}
#endif
