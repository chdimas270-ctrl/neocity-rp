// Heists in the GTA Online sandbox (2026-10-31, game batch 107; the user: "Try to implement heist mission script for
// custom heist missions in online (take from singleplayer or think something out)"). A heist is a mission the game plays
// with its contact missions' objectives (macport_jobs.cpp), its steps described in a small JSON file: the port's own
// below (places of the story's heists: a Fleeca branch, Blaine County Savings, a Gruppe Sechs van), or a player's own in
// Documents/Rockstar Games/GTA V/Online/heists/<name>.json (one of a built-in heist's name replaces it; the trainer
// writes the built-in ones into heists/examples to start from). In a session the host's heist takes every player along
// and the take is shared out equally; a custom heist plays in a session where every player has the same file.
//
// The format (every key but "name" and "steps" may be left out; models and weapons by name or by hash):
// {
//   "name": "The Fleeca Job", "description": "...", "players": [1, 4],
//   "start": [x, y, z, heading],                                    where the crew begins
//   "vehicles": [{"model": "sultan", "at": [x, y, z, heading], "colour": 0}],
//   "peds": [{"model": "s_m_m_security_01", "at": [x, y, z, heading], "weapon": "WEAPON_PISTOL"}],	armed: hostile
//   "steps": [                                         in order, each one's "text" its objective (~y~ etc.: the game's colours)
//     {"text": "Get in the ~b~getaway car.~s~", "getin": 0},                a vehicle of "vehicles", by its place
//     {"text": "Go to the ~y~bank.~s~", "goto": [x, y, z], "radius": 6},
//     {"text": "Crack the ~g~vault.~s~", "hack": [x, y, z, heading], "model": "prop_ld_keypad_01", "seconds": 15,
//      "label": "CRACKING", "radius": 2, "alarm": 2,                       the crew's wanted level when the step starts
//      "door": {"model": "v_ilev_gb_vauldr", "at": [x, y, z], "turn": -90},     a map door opened when it's done
//      (batch 108: or "closed": deg, "open": deg, its headings: shut from the start until done, then open)
//      "blast": true},                                     a charge going off there when it's done (or "blast": [x, y, z]);
//                                    batch 108: any explosion there (a sticky bomb the crew threw, every heist hands out five) does it
//     {"text": "Grab the ~g~cash.~s~", "loot": [[x, y, z, heading], ...], "model": "prop_cash_pile_01", "value": 25000,
//      "grab": "pile", "stacks": 8},  batch 108: a pile, knelt at with E (each tap a handful: stacks of them share its value);
//                                       "bag": picked up with E; "none": walked over, as before
//     {"text": "Take out the ~r~guards.~s~", "kill": [0, 1]},               peds of "peds", by their place
//     {"text": "Get back in the ~b~getaway car.~s~", "getin": 0},          batch 108: the same vehicle again
//     {"text": "Lose the cops.", "escape": true},
//     {"text": "Take the cash to the ~y~lock-up.~s~", "goto": [x, y, z], "radius": 4}
//   ],
//   "unlock": [{"model": "v_ilev_bank4door01", "at": [x, y, z]}],         batch 108: map doors unlocked while it runs
//   "lives": 2, "drop": 10, "getaway": "any"     batch 115: the crew's lives per member (shared; 0 no limit), the take's
//                                                percent dropped where someone dies, a lost getaway car: "any" vehicle or "fail"
// }
// 2026-10-31 (batch 108, the user: "think of more logical mission steps in those heists (getaway car is immediately in front
// of the bank, we start the mission right in front of the bank)"): the port's heists start a drive away, at a car the 2014
// job library parks there, go in through the bank's doors, grab the cash by hand, get back to the car, lose the cops and
// end at a hideout further on. Starts, cars and drop-offs are places of that library's jobs (on roads, on the ground).
// The vaults (the user: "no drilling and cracking or whatever, just a sticky bomb detonation should be good enough"): a
// charge planted in 3 s by the door, or a sticky bomb of the crew's set off there, blows it open.
// Batch 109: a step's "respawn": [x, y, z, heading] is where a crew member who dies during it comes back (the FIB
// building's floors); a go-to place counts at its own "radius" (it was 6 m at least); a step with a "warp" is done once
// someone goes through it (a door's warp leads only a few metres).
#import <Foundation/Foundation.h>
#include <string.h>
#include <string>
#include <vector>

#include <macport/macport_jobs.h>
#include "heists.h"

// ---- the port's own heists (positions looked at on the Mac: the banks' rooms and doors with the "rooms" test verb)
static const struct { const char *id, *json; } kBuiltInHeists[] = {
	{ "fleeca_job", R"HEIST({
  "name": "The Fleeca Job",
  "description": "From Pacific Bluffs up the Great Ocean Highway to its Fleeca branch: blow the vault door with a sticky bomb, grab the cash, back to the car, lose the cops, hide it at a vineyard in the Tongva Hills.",
  "players": [1, 4],
  "start": [-1993.0, -486.7, 10.6, 351.0],
  "vehicles": [{"model": "sultan", "at": [-1991.17, -474.98, 10.61, 230.6], "colour": 0}],
  "peds": [
    {"model": "a_f_y_business_01", "at": [-2964.3, 482.9, 15.7, 270.0]},
    {"model": "a_m_y_business_02", "at": [-2963.5, 480.5, 15.7, 300.0]}
  ],
  "unlock": [{"model": "v_ilev_genbankdoor2", "at": [-2965.84, 482.93, 16.22]}],
  "steps": [
    {"text": "Get in the ~b~getaway car.~s~", "getin": 0, "target": "Getaway car"},
    {"text": "Drive to the ~y~Fleeca bank~s~ on the Great Ocean Highway.", "goto": [-2971.0, 483.0, 15.3], "radius": 10, "target": "Fleeca"},
    {"text": "Blow the ~y~vault door~s~ with a sticky bomb.", "sticky": [-2958.2, 481.9, 15.8], "stickyRadius": 2.0,
     "door": {"model": "v_ilev_gb_vauldr", "at": [-2958.54, 482.27, 15.84], "turn": 90}, "target": "Vault door"},
    {"text": "Grab the ~g~cash~s~ in the vault.", "loot": [[-2957.0, 483.6, 14.7, 0.0], [-2956.0, 484.2, 14.7, 90.0], [-2955.4, 483.3, 14.7, 45.0]],
     "model": "prop_cash_pile_01", "value": 40000, "grab": "pile", "stacks": 8, "alarm": 2, "target": "Cash"},
    {"text": "Get back in the ~b~getaway car.~s~", "getin": 0, "target": "Getaway car"},
    {"text": "Lose the cops.", "escape": true},
    {"text": "Take the cash to the ~y~vineyard~s~ in the Tongva Hills.", "goto": [-1894.1, 2020.5, 139.8], "radius": 10, "target": "Drop-off"}
  ]
})HEIST" },
	{ "paleto_score", R"HEIST({
  "name": "The Paleto Score",
  "description": "From Procopio Beach into Paleto Bay: in through Blaine County Savings' front doors (its guards turn on you inside), take them out, blow the vault door with a sticky bomb, grab the cash, back to the car, lose the cops, hide it at the Paleto Forest sawmill.",
  "players": [1, 4],
  "start": [1446.6, 6546.6, 14.3, 250.0],
  "vehicles": [{"model": "granger", "at": [1455.0, 6543.5, 14.4, 100.0], "colour": 0}],
  "peds": [
    {"model": "s_m_m_security_01", "at": [-109.4, 6467.2, 31.6, 225.0], "weapon": "WEAPON_PISTOL", "calm": true},
    {"model": "s_m_m_security_01", "at": [-108.7, 6468.7, 31.6, 200.0], "weapon": "WEAPON_PUMPSHOTGUN", "calm": true},
    {"model": "a_f_y_business_01", "at": [-110.6, 6465.8, 31.6, 45.0], "hostage": true}
  ],
  "alert": {"at": [-108.8, 6466.2, 31.6], "radius": 3.8},
  "hostages": {"at": [-108.8, 6466.2, 31.6], "radius": 3.8},
  "unlock": [
    {"model": "v_ilev_bank4door01", "at": [-109.65, 6462.11, 31.98]},
    {"model": "v_ilev_bank4door02", "at": [-111.48, 6463.94, 31.98]},
    {"model": "v_ilev_cbankcountdoor01", "at": [-108.91, 6469.10, 31.91]}
  ],
  "steps": [
    {"text": "Get in the ~b~getaway car.~s~", "getin": 0, "target": "Getaway car"},
    {"text": "Drive to ~y~Blaine County Savings~s~ in Paleto Bay.", "goto": [-114.3, 6459.3, 31.4], "radius": 9, "target": "Bank"},
    {"text": "Go in and take out the ~r~guards.~s~", "kill": [0, 1], "target": "Guard"},
    {"text": "Blow the ~y~vault door~s~ with a sticky bomb.", "sticky": [-105.0, 6472.9, 31.8], "stickyRadius": 2.2, "alarm": 3,
     "door": {"model": "v_ilev_cbankvauldoor01", "at": [-104.60, 6473.44, 31.80], "closed": 45, "open": 150}, "target": "Vault door"},
    {"text": "Grab the ~g~cash~s~ in the vault.", "loot": [[-104.2, 6474.3, 30.6, 0.0], [-104.9, 6474.6, 30.6, 45.0], [-103.6, 6473.9, 30.6, 90.0], [-104.4, 6475.1, 30.6, 0.0]],
     "model": "prop_cash_pile_01", "value": 50000, "grab": "pile", "stacks": 6, "target": "Cash"},
    {"text": "Get back in the ~b~getaway car.~s~", "getin": 0, "target": "Getaway car"},
    {"text": "Lose the cops.", "escape": true},
    {"text": "Take the cash to the ~y~sawmill~s~ in the Paleto Forest.", "goto": [-662.3, 5255.8, 75.3], "radius": 10, "target": "Drop-off"}
  ]
})HEIST" },
	{ "armored_car", R"HEIST({
  "name": "The Armored Car Job (Loud)",
  "description": "Ambush a Gruppe Sechs van on its round by Legion Square: take out its guards, stick a sticky bomb on its back doors and set it off, grab the cash bags, back to the car, lose the cops, take them to the Jetsam docks.",
  "players": [1, 4],
  "start": [-23.5, -230.2, 45.2, 149.0],
  "vehicles": [
    {"model": "buffalo", "at": [-27.11, -236.15, 45.22, 159.2], "colour": 0},
    {"model": "stockade", "at": [158.3, -1031.0, 29.3, 70.0], "colour": -1, "invincible": true}
  ],
  "peds": [
    {"model": "s_m_m_security_01", "at": [159.0, -1029.1, 29.3, 160.0], "weapon": "WEAPON_SMG"},
    {"model": "s_m_m_security_01", "at": [161.1, -1033.6, 29.3, 250.0], "weapon": "WEAPON_PISTOL"}
  ],
  "steps": [
    {"text": "Get in the ~b~car.~s~", "getin": 0, "target": "Car"},
    {"text": "Drive to the ~y~Gruppe Sechs van~s~ by Legion Square.", "goto": [166.0, -1020.0, 29.4], "radius": 14, "target": "Van"},
    {"text": "Take out the ~r~guards.~s~", "kill": [0, 1], "target": "Guard"},
    {"text": "Blow the van's ~y~back doors~s~ with a sticky bomb.", "sticky": {"vehicle": 1, "offset": [0.0, -3.3, 0.5]}, "stickyRadius": 2.0,
     "vehicleDoors": 1, "target": "Back doors"},
    {"text": "Grab the ~g~cash bags.~s~", "loot": [[161.9, -1032.8, 28.5, 70.0], [162.2, -1031.9, 28.5, 160.0], [162.5, -1032.5, 28.5, 30.0]],
     "model": "prop_money_bag_01", "value": 30000, "grab": "bag", "alarm": 2, "target": "Cash bag"},
    {"text": "Get back in the ~b~car.~s~", "getin": 0, "target": "Car"},
    {"text": "Lose the cops.", "escape": true},
    {"text": "Take the cash to the ~y~Jetsam docks.~s~", "goto": [760.4, -2943.2, 5.8], "radius": 8, "target": "Drop-off"}
  ]
})HEIST" },
	{ "armored_quiet", R"HEIST({
  "name": "The Armored Car Job (Quiet)",
  "description": "A Gruppe Sechs guard lives in West Vinewood: get into his apartment and steal his uniform, drive to the depot in La Mesa, take one of their armored vans, ride along in its convoy behind a police cruiser, then break away with the cash (five stars), lose the cops and deliver the van by the airport.",
  "players": [1, 4],
  "start": [-64.5, -11.4, 69.4, 90.0],
  "vehicles": [
    {"model": "police3", "at": [875.2, -1680.0, 29.5, 0.0], "colour": -1},
    {"model": "stockade", "at": [870.0, -1686.0, 29.5, 0.0], "colour": -1},
    {"model": "stockade", "at": [880.0, -1686.0, 29.5, 0.0], "colour": -1, "locked": true, "invincible": true},
    {"model": "stockade", "at": [870.0, -1694.0, 29.5, 0.0], "colour": -1},
    {"model": "granger", "at": [-62.4, -13.5, 68.4, 167.0], "colour": 0}
  ],
  "peds": [
    {"model": "s_m_y_cop_01", "at": [875.2, -1680.0, 29.5, 0.0], "in": 0, "calm": true, "weapon": "WEAPON_PISTOL"},
    {"model": "s_m_m_security_01", "at": [870.0, -1686.0, 29.5, 0.0], "in": 1},
    {"model": "s_m_m_security_01", "at": [870.0, -1694.0, 29.5, 0.0], "in": 3}
  ],
  "convoy": {"vehicles": [0, 1, 2, 3], "to": [228.0, 199.0, 105.4], "speed": 13},
  "steps": [
    {"text": "A Gruppe Sechs guard lives here: go into his ~y~apartment.~s~", "goto": [-106.19, -8.82, 70.53], "radius": 1.5,
     "warp": [-108.4, -8.3, 70.52, 70.0], "target": "Guard's apartment"},
    {"text": "Steal his ~y~Gruppe Sechs uniform.~s~", "goto": [-111.4, -11.3, 70.52], "radius": 1.2, "outfit": "s_m_m_security_01", "target": "Uniform"},
    {"text": "Leave the ~y~apartment.~s~", "goto": [-108.4, -8.3, 70.52], "radius": 1.2, "warp": [-104.6, -9.4, 70.53, 250.0], "target": "Door"},
    {"text": "Get in the ~b~car.~s~", "getin": 4, "target": "Car"},
    {"text": "Drive to the ~y~Gruppe Sechs depot~s~ in La Mesa.", "goto": [875.2, -1669.8, 29.5], "radius": 12, "target": "Depot"},
    {"text": "Get in your ~b~armored van~s~ in the convoy.", "getin": 2, "target": "Your van"},
    {"text": "Drive with the ~b~convoy.~s~", "convoyGo": true, "follow": 1, "seconds": 70},
    {"text": "Break away from the ~b~convoy~s~ with the cash!", "away": 1, "radius": 120, "alarm": 5},
    {"text": "Lose the cops.", "escape": true},
    {"text": "Deliver the van to the ~y~drop-off~s~ by the airport.", "goto": [-732.8, -2550.0, 13.0], "radius": 10, "take": 175000, "target": "Drop-off"}
  ]
})HEIST" },
	{ "pacific_standard", R"HEIST({
  "name": "The Pacific Standard Job",
  "description": "From Mirror Park to the Pacific Standard on Vinewood Boulevard: the people inside put their hands up, but someone has to keep aiming at them or they run and call the cops (4 stars). Blow the vault door with a sticky bomb, grab the cash, back to the car (4 stars now anyway), lose the cops, hide it in the Vinewood Hills.",
  "players": [1, 4],
  "start": [1039.2, -283.8, 49.3, 339.0],
  "vehicles": [{"model": "tailgater", "at": [1043.64, -272.29, 49.89, 146.0], "colour": 0}],
  "peds": [
    {"model": "s_m_m_security_01", "at": [238.5, 214.2, 106.3, 270.0], "weapon": "WEAPON_PISTOL", "hostage": true},
    {"model": "a_m_m_business_01", "at": [241.8, 216.8, 106.3, 300.0], "hostage": true},
    {"model": "a_f_m_business_02", "at": [244.0, 218.6, 106.3, 120.0], "hostage": true},
    {"model": "u_m_m_bankman", "at": [247.5, 218.0, 106.3, 90.0], "hostage": true},
    {"model": "a_f_y_business_02", "at": [246.0, 214.6, 106.3, 20.0], "hostage": true}
  ],
  "hostages": {"at": [242.5, 215.5, 106.3], "radius": 9, "control": 20, "alarm": 4},
  "steps": [
    {"text": "Get in the ~b~car.~s~", "getin": 0, "target": "Car"},
    {"text": "Drive to the ~y~Pacific Standard~s~ on Vinewood Boulevard.", "goto": [227.5, 213.4, 105.5], "radius": 9, "target": "Pacific Standard"},
    {"text": "Go in and hold up the ~y~bank.~s~", "goto": [242.5, 215.5, 106.3], "radius": 6, "target": "Bank"},
    {"text": "Go down to the vault and blow its ~y~door~s~ with a sticky bomb.", "sticky": [254.2, 224.3, 102.0], "stickyRadius": 2.0,
     "door": {"model": "v_ilev_bk_vaultdoor", "at": [255.23, 223.98, 102.39], "closed": 160, "open": 70}, "target": "Vault door"},
    {"text": "Grab the ~g~cash~s~ in the vault.", "loot": [[253.6, 221.3, 100.7, 0.0], [254.5, 221.0, 100.7, 60.0], [252.9, 221.9, 100.7, 120.0]],
     "model": "prop_cash_pile_01", "value": 70000, "grab": "pile", "stacks": 8, "target": "Cash"},
    {"text": "Get back to the ~b~car.~s~", "getin": 0, "alarm": 4, "release": true, "target": "Car"},
    {"text": "Lose the cops.", "escape": true},
    {"text": "Take the cash to the ~y~hideout~s~ in the Vinewood Hills.", "goto": [-182.1, 1291.2, 302.6], "radius": 9, "target": "Drop-off"}
  ]
})HEIST" },
	{ "fib_job", R"HEIST({
  "name": "The FIB Job",
  "description": "A chopper from a Pillbox roof to the FIB building: land on its roof or jump with your parachute, drop in through the skylight, take the server room's drive, then the alarm (4 stars) and your chopper gone: down the stairwell to the 47th floor through the agents, its lift to the lobby, fight your way out, find a car, lose the cops, take the drive to Lester's.",
  "players": [1, 4],
  "parachute": true,
  "start": [493.5, -42.0, 88.9, 120.0],
  "vehicles": [{"model": "maverick", "at": [486.9, -45.9, 88.4, 328.0], "colour": -1}],
  "peds": [
    {"model": "s_m_m_fiboffice_01", "at": [145.0, -743.0, 258.15, 200.0], "weapon": "WEAPON_PISTOL", "calm": true},
    {"model": "s_m_m_fiboffice_01", "at": [142.0, -754.0, 258.15, 20.0], "weapon": "WEAPON_PISTOL", "calm": true},
    {"model": "s_m_y_swat_01", "at": [128.0, -760.5, 45.75, 60.0], "weapon": "WEAPON_CARBINERIFLE", "calm": true},
    {"model": "s_m_m_fiboffice_01", "at": [120.0, -755.0, 45.75, 60.0], "weapon": "WEAPON_SMG", "calm": true},
    {"model": "s_m_y_swat_01", "at": [112.5, -749.0, 45.75, 60.0], "weapon": "WEAPON_CARBINERIFLE", "calm": true},
    {"model": "s_m_m_fiboffice_01", "at": [107.5, -746.5, 45.75, 90.0], "weapon": "WEAPON_PISTOL", "calm": true},
    {"model": "s_m_m_fiboffice_01", "at": [134.5, -745.5, 258.15, 250.0], "weapon": "WEAPON_SMG", "calm": true},
    {"model": "s_m_y_swat_01", "at": [121.5, -731.5, 258.15, 200.0], "weapon": "WEAPON_CARBINERIFLE", "calm": true},
    {"model": "s_m_y_swat_01", "at": [128.0, -733.0, 250.15, 20.0], "weapon": "WEAPON_CARBINERIFLE", "calm": true},
    {"model": "s_m_m_fiboffice_01", "at": [128.0, -733.0, 242.15, 20.0], "weapon": "WEAPON_SMG", "calm": true},
    {"model": "s_m_y_swat_01", "at": [128.0, -733.0, 238.15, 20.0], "weapon": "WEAPON_CARBINERIFLE", "calm": true},
    {"model": "s_m_m_fiboffice_01", "at": [125.6, -729.6, 234.15, 160.0], "weapon": "WEAPON_PISTOL", "calm": true},
    {"model": "s_m_y_swat_01", "at": [121.0, -730.5, 234.15, 70.0], "weapon": "WEAPON_CARBINERIFLE", "calm": true},
    {"model": "s_m_m_fiboffice_01", "at": [116.5, -738.0, 234.15, 340.0], "weapon": "WEAPON_SMG", "calm": true},
    {"model": "s_m_y_swat_01", "at": [113.5, -748.0, 234.15, 340.0], "weapon": "WEAPON_CARBINERIFLE", "calm": true},
    {"model": "s_m_m_fiboffice_01", "at": [116.5, -754.5, 234.15, 340.0], "weapon": "WEAPON_PISTOL", "calm": true},
    {"model": "s_m_y_swat_01", "at": [122.0, -761.0, 234.15, 290.0], "weapon": "WEAPON_CARBINERIFLE", "calm": true},
    {"model": "s_m_m_fiboffice_01", "at": [131.0, -766.5, 234.15, 250.0], "weapon": "WEAPON_SMG", "calm": true},
    {"model": "s_m_y_swat_01", "at": [138.0, -767.5, 234.15, 70.0], "weapon": "WEAPON_CARBINERIFLE", "calm": true}
  ],
  "steps": [
    {"text": "Get in the ~b~chopper.~s~", "getin": 0, "target": "Chopper"},
    {"text": "Get onto the ~y~FIB building's roof~s~: land on it, or jump and open your parachute.", "goto": [149.0, -750.0, 263.97], "radius": 10, "landed": true, "target": "FIB roof"},
    {"text": "Drop in through the ~y~skylight.~s~", "goto": [149.0, -750.0, 263.97], "radius": 1.5, "warp": [149.0, -750.0, 258.15, 300.0], "target": "Skylight"},
    {"text": "Steal the ~g~server drive~s~ in the Communications room.", "loot": [[154.8, -746.2, 258.36, 270.0]], "model": "prop_cs_server_drive", "value": 250000, "grab": "bag",
     "respawn": [149.0, -750.0, 258.15, 300.0], "target": "Server drive"},
    {"text": "The alarm's up and your chopper's gone: get to the ~y~stairwell.~s~", "goto": [128.0, -733.0, 258.15], "radius": 2.5,
     "alarm": 4, "explode": 0, "alert": true, "respawn": [149.0, -750.0, 258.15, 300.0], "target": "Stairwell"},
    {"text": "Fight your way down the stairs to the ~y~47th floor.~s~", "goto": [127.48, -734.89, 234.15], "radius": 2.5, "respawn": [128.0, -733.0, 258.15, 200.0], "target": "47th floor"},
    {"text": "Get through the 47th floor to its ~y~lift.~s~", "goto": [135.10, -764.67, 234.15], "radius": 1.5, "warp": [137.92, -765.69, 45.75, 160.0],
     "respawn": [127.48, -734.89, 234.15, 350.0], "target": "Lift"},
    {"text": "Fight your way out of the ~r~FIB building.~s~", "goto": [101.0, -743.9, 45.7], "radius": 6, "respawn": [137.92, -765.69, 45.75, 160.0], "target": "Way out"},
    {"text": "Find a ~b~car.~s~", "getin": "any"},
    {"text": "Lose the cops.", "escape": true},
    {"text": "Take the drive to ~y~Lester's house.~s~", "goto": [1274.91, -1721.51, 54.66], "radius": 6, "target": "Lester's house"}
  ]
})HEIST" },
};

static NSString *HeistsDir() { return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/Rockstar Games/GTA V/Online/heists"]; }

static id Get(id d, NSString *key) { return [d isKindOfClass:NSDictionary.class] ? ((NSDictionary *)d)[key] : nil; }
static NSArray *ListOf(id v) { return [v isKindOfClass:NSArray.class] ? v : @[]; }
static double Number(id v, double fallback) { return [v isKindOfClass:NSNumber.class] ? [v doubleValue] : fallback; }
static NSString *Text(id v) { return [v isKindOfClass:NSString.class] ? v : @""; }
static void Copy(char *out, size_t size, NSString *text) { strlcpy(out, text.UTF8String ?: "", size); }

// rage::atStringHash: Jenkins one-at-a-time on lower case ('\' as '/'), as the game names its models and weapons
static unsigned Hash(NSString *name)
{
	unsigned h = 0;
	for (const char *s = name.UTF8String ?: ""; *s; s++)
	{
		unsigned c = (unsigned char)*s;
		if (c >= 'A' && c <= 'Z') c += 32;
		else if (c == '\\') c = '/';
		h += c;
		h += h << 10;
		h ^= h >> 6;
	}
	h += h << 3;
	h ^= h >> 11;
	h += h << 15;
	return h;
}
static unsigned ModelOf(id v, NSString *fallback)
{
	if ([v isKindOfClass:NSNumber.class]) return (unsigned)[v longLongValue];
	if ([v isKindOfClass:NSString.class] && [v length]) return Hash(v);
	return fallback ? Hash(fallback) : 0;
}
// [x, y, z(, heading)]; false for none
static bool HeistPoint(id v, float *x, float *y, float *z, float *heading)
{
	NSArray *a = ListOf(v);
	if (a.count < 3) return false;
	*x = (float)Number(a[0], 0);
	*y = (float)Number(a[1], 0);
	*z = (float)Number(a[2], 0);
	if (heading) *heading = (float)(a.count > 3 ? Number(a[3], 0) : 0);
	return true;
}

static int ParseHeist(NSData *data, MacportJob *out)
{
	memset(out, 0, sizeof(*out));
	id root = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
	NSArray *steps = ListOf(Get(root, @"steps"));
	if (!steps.count) return 0;
	out->type = 0;	// a mission
	out->heist = 1;
	Copy(out->name, sizeof(out->name), Text(Get(root, @"name")).length ? Text(Get(root, @"name")) : @"Heist");
	Copy(out->description, sizeof(out->description), Text(Get(root, @"description")));
	NSArray *players = ListOf(Get(root, @"players"));
	out->minPlayers = (int)Number(players.firstObject, 1);
	out->maxPlayers = (int)Number(players.lastObject, 4);
	HeistPoint(Get(root, @"start"), &out->start.x, &out->start.y, &out->start.z, &out->start.heading);
	for (id v in ListOf(Get(root, @"vehicles")))
	{
		if (out->vehicles >= MPJ_VEHICLES) break;
		MacportJobEntity &e = out->vehicle[out->vehicles];
		if (!HeistPoint(Get(v, @"at"), &e.x, &e.y, &e.z, &e.heading)) continue;
		e.model = ModelOf(Get(v, @"model"), @"sultan");
		e.colour = (int)Number(Get(v, @"colour"), -1);
		e.priority = -1;
		e.inVehicle = -1;
		e.locked = Number(Get(v, @"locked"), 0) != 0;	// batch 108: until the disguise's step is done
		e.invincible = Number(Get(v, @"invincible"), 0) != 0;
		out->vehicles++;
	}
	// batch 108: calm guards turn hostile when the crew comes in here; hostages; a convoy
	id alert = Get(root, @"alert");
	if (HeistPoint(Get(alert, @"at"), &out->alertX, &out->alertY, &out->alertZ, nullptr))
		out->alertRadius = (float)Number(Get(alert, @"radius"), 8);
	id hostages = Get(root, @"hostages");
	if (HeistPoint(Get(hostages, @"at"), &out->hostX, &out->hostY, &out->hostZ, nullptr))
	{
		out->hostRadius = (float)Number(Get(hostages, @"radius"), 10);
		out->hostControl = (float)Number(Get(hostages, @"control"), 0);
		out->hostAlarm = MAX(0, MIN((int)Number(Get(hostages, @"alarm"), 4), 5));
	}
	id convoy = Get(root, @"convoy");
	for (id v in ListOf(Get(convoy, @"vehicles")))
	{
		const int k = (int)Number(v, -1);
		if (k >= 0 && k < out->vehicles && out->convoys < (int)(sizeof(out->convoy) / sizeof(out->convoy[0])))
			out->convoy[out->convoys++] = k;
	}
	HeistPoint(Get(convoy, @"to"), &out->convoyX, &out->convoyY, &out->convoyZ, nullptr);
	out->convoySpeed = (float)Number(Get(convoy, @"speed"), 14);
	out->parachute = Number(Get(root, @"parachute"), 0) != 0;
	// batch 115: a death costs the crew a life and part of the take (dropped there), the getaway car's loss
	out->lives = MAX(0, (int)Number(Get(root, @"lives"), 2));
	out->dropPercent = MAX(0, MIN((int)Number(Get(root, @"drop"), 10), 100));
	id getaway = Get(root, @"getaway");
	out->getawayFail = [getaway isKindOfClass:[NSString class]] && [(NSString *)getaway caseInsensitiveCompare:@"fail"] == NSOrderedSame;
	for (id v in ListOf(Get(root, @"unlock")))	// batch 108
	{
		MacportJobDoor &d = out->unlock[out->unlocks];
		if (out->unlocks >= (int)(sizeof(out->unlock) / sizeof(out->unlock[0])) || !HeistPoint(Get(v, @"at"), &d.x, &d.y, &d.z, nullptr))
			continue;
		d.model = ModelOf(Get(v, @"model"), nil);
		if (d.model)
			out->unlocks++;
	}
	for (id v in ListOf(Get(root, @"peds")))
	{
		if (out->peds >= MPJ_PEDS) break;
		MacportJobEntity &e = out->ped[out->peds];
		if (!HeistPoint(Get(v, @"at"), &e.x, &e.y, &e.z, &e.heading)) continue;
		e.model = ModelOf(Get(v, @"model"), @"a_m_y_business_01");
		e.weapon = ModelOf(Get(v, @"weapon"), nil);
		e.colour = -1;
		e.priority = -1;
		e.calm = Number(Get(v, @"calm"), 0) != 0;	// batch 108
		e.hostage = Number(Get(v, @"hostage"), 0) != 0;
		e.inVehicle = (int)Number(Get(v, @"in"), -1);
		out->peds++;
	}
	for (NSUInteger i = 0; i < steps.count && i < MPJ_RULES; i++)
	{
		id s = steps[i];
		const int p = (int)i;
		MacportJobRule &r = out->rule[i];
		Copy(r.text, sizeof(r.text), Text(Get(s, @"text")));
		Copy(r.target, sizeof(r.target), Text(Get(s, @"target")));
		r.alarm = MAX(0, MIN((int)Number(Get(s, @"alarm"), 0), 5));
		r.escape = Number(Get(s, @"escape"), 0) != 0;
		r.blast = Number(Get(s, @"blast"), 0) != 0 || HeistPoint(Get(s, @"blast"), &r.blastX, &r.blastY, &r.blastZ, nullptr);
		r.hold = (float)Number(Get(s, @"seconds"), 0);
		Copy(r.holdLabel, sizeof(r.holdLabel), Text(Get(s, @"label")));
		id door = Get(s, @"door");
		if (door && HeistPoint(Get(door, @"at"), &r.doorX, &r.doorY, &r.doorZ, nullptr))
		{
			r.door = ModelOf(Get(door, @"model"), nil);
			r.doorTurn = (float)Number(Get(door, @"turn"), 90);
			// batch 108: its headings: shut from the start, open once done
			if ([Get(door, @"closed") isKindOfClass:NSNumber.class] && [Get(door, @"open") isKindOfClass:NSNumber.class])
			{
				r.doorShut = 1;
				r.doorClosed = (float)Number(Get(door, @"closed"), 0);
				r.doorOpen = (float)Number(Get(door, @"open"), 0);
			}
		}
		const float radius = (float)Number(Get(s, @"radius"), 0);
		// batch 108: a sticky bomb set off there (a place, or a vehicle's own: its back doors)
		r.stickyVehicle = r.vehicleDoors = r.explode = r.follow = r.away = -1;
		id sticky = Get(s, @"sticky");
		if (HeistPoint(sticky, &r.stickyX, &r.stickyY, &r.stickyZ, nullptr) || HeistPoint(Get(sticky, @"at"), &r.stickyX, &r.stickyY, &r.stickyZ, nullptr))
			r.sticky = 1;
		else if (HeistPoint(Get(sticky, @"offset"), &r.stickyX, &r.stickyY, &r.stickyZ, nullptr))
		{
			r.sticky = 1;
			r.stickyVehicle = (int)Number(Get(sticky, @"vehicle"), -1);
		}
		r.stickyRadius = (float)Number(Get(s, @"stickyRadius"), 2.0);
		r.vehicleDoors = (int)Number(Get(s, @"vehicleDoors"), -1);
		r.warp = HeistPoint(Get(s, @"warp"), &r.warpX, &r.warpY, &r.warpZ, &r.warpHeading);
		r.respawn = HeistPoint(Get(s, @"respawn"), &r.respawnX, &r.respawnY, &r.respawnZ, &r.respawnHeading);	// batch 109
		r.anyVehicle = [Text(Get(s, @"getin")).lowercaseString isEqualToString:@"any"];
		r.explode = (int)Number(Get(s, @"explode"), -1);
		r.outfit = Text(Get(s, @"outfit")).length ? ModelOf(Get(s, @"outfit"), nil) : 0;
		r.landed = Number(Get(s, @"landed"), 0) != 0;
		r.follow = (int)Number(Get(s, @"follow"), -1);
		r.followSeconds = (float)Number(Get(s, @"seconds"), 60);
		r.away = (int)Number(Get(s, @"away"), -1);
		r.awayRadius = radius > 0 ? radius : 100;
		r.convoyGo = Number(Get(s, @"convoyGo"), 0) != 0;
		r.release = Number(Get(s, @"release"), 0) != 0;
		r.take = (int)Number(Get(s, @"take"), 0);
		r.alertGo = Number(Get(s, @"alert"), 0) != 0;
		const int getin = (int)Number(Get(s, @"getin"), -1);
		if (getin >= 0 && getin < out->vehicles && out->vehicle[getin].priority >= 0 && out->agains < MPJ_RULES)
			out->again[out->agains++] = { getin, p };	// batch 108: the getaway car again, after the bank
		else if (getin >= 0 && getin < out->vehicles)
		{
			out->vehicle[getin].priority = p;
			out->vehicle[getin].rule = 4;
		}
		// batch 108: how the step's cash is taken: a pile knelt at (a handful a tap), a bag picked up, or walked over
		NSString *grab = Text(Get(s, @"grab")).lowercaseString, *model = Text(Get(s, @"model")).lowercaseString;
		if (!grab.length && ListOf(Get(s, @"loot")).count)	// a heist file from before: by what its cash is
			grab = [model containsString:@"bag"] ? @"bag" : !model.length || [model containsString:@"cash"] || [model containsString:@"money"] ? @"pile" : @"none";
		r.grab = [grab isEqualToString:@"pile"] ? 1 : [grab isEqualToString:@"bag"] ? 2 : 0;
		r.stacks = MAX(1, MIN((int)Number(Get(s, @"stacks"), r.grab == 1 ? 8 : 1), 40));
		MacportJobEntity at;
		memset(&at, 0, sizeof(at));
		if (HeistPoint(Get(s, @"goto"), &at.x, &at.y, &at.z, &at.heading) && out->gotos < MPJ_GOTOS)
		{
			at.priority = p;
			at.rule = 4;
			at.radius = radius;
			out->go[out->gotos++] = at;
		}
		if (HeistPoint(Get(s, @"hack"), &at.x, &at.y, &at.z, &at.heading))
		{
			at.priority = p;
			at.rule = 13;
			at.radius = radius;
			at.model = ModelOf(Get(s, @"model"), nil);
			if (at.model && out->objects < MPJ_OBJECTS)	// something to stand by (a keypad); else just the place
				out->object[out->objects++] = at;
			else if (!at.model && out->gotos < MPJ_GOTOS)
				out->go[out->gotos++] = at;
		}
		for (id v in ListOf(Get(s, @"loot")))
		{
			MacportJobEntity cash;
			memset(&cash, 0, sizeof(cash));
			if (out->objects >= MPJ_OBJECTS || !HeistPoint(v, &cash.x, &cash.y, &cash.z, &cash.heading)) continue;
			cash.model = ModelOf(Get(s, @"model"), @"prop_cash_pile_01");
			cash.priority = p;
			cash.rule = 1;	// collect (no drop-off: having it is the objective)
			cash.value = (int)Number(Get(s, @"value"), 10000);
			cash.colour = -1;
			out->object[out->objects++] = cash;
		}
		for (id v in ListOf(Get(s, @"kill")))
		{
			const int k = (int)Number(v, -1);
			if (k < 0 || k >= out->peds) continue;
			out->ped[k].priority = p;
			out->ped[k].rule = 2;
		}
	}
	out->rules = (int)MIN(steps.count, (NSUInteger)MPJ_RULES);
	return out->rules;
}

static NSData *HeistData(NSString *ident)
{
	if (![ident rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"/\\"]].length)
	{
		NSData *file = [NSData dataWithContentsOfFile:[HeistsDir() stringByAppendingPathComponent:[ident stringByAppendingPathExtension:@"json"]]];
		if (file) return file;	// a player's own (or theirs in place of a built-in one)
	}
	for (const auto &h : kBuiltInHeists)
		if ([ident isEqualToString:@(h.id)])
			return [@(h.json) dataUsingEncoding:NSUTF8StringEncoding];
	return nil;
}

extern "C" __attribute__((visibility("default"))) int compat_HeistLoad(const char *id, MacportJob *out)
{
	@autoreleasepool
	{
		NSData *data = HeistData(@(id ?: ""));
		const int rules = ParseHeist(data, out);
		NSLog(@"[heists] %s: %s (%d steps)", id, data ? "read" : "not found", rules);
		return rules > 0;
	}
}

// The trainer's list: the built-in heists, then the folder's (a file of a built-in one's name in its place)
std::vector<HeistInfo> heist_list()
{
	std::vector<HeistInfo> out;
	@autoreleasepool
	{
		NSMutableArray<NSString *> *ids = [NSMutableArray array];
		for (const auto &h : kBuiltInHeists)
			[ids addObject:@(h.id)];
		NSArray<NSString *> *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:HeistsDir() error:nil] ?: @[];
		for (NSString *f in [files sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)])
		{
			NSString *ident = f.stringByDeletingPathExtension;
			if ([f.pathExtension.lowercaseString isEqualToString:@"json"] && ![ident containsString:@" "] && ident.length < 40 && ![ids containsObject:ident])
				[ids addObject:ident];
		}
		for (NSString *ident in ids)
		{
			MacportJob job;
			if (!ParseHeist(HeistData(ident), &job))
				continue;
			bool builtIn = false;
			for (const auto &h : kBuiltInHeists)
				builtIn |= [ident isEqualToString:@(h.id)];
			const bool replaced = builtIn && [[NSFileManager defaultManager] fileExistsAtPath:[HeistsDir() stringByAppendingPathComponent:[ident stringByAppendingPathExtension:@"json"]]];
			out.push_back({ ident.UTF8String, job.name, job.description, job.rules, !builtIn || replaced });
		}
	}
	return out;
}

// The built-in heists as files to start from: heists/examples/<id>.json (that folder isn't read); the folder, or "" if
// they couldn't be written
std::string heist_write_examples()
{
	@autoreleasepool
	{
		NSString *dir = [HeistsDir() stringByAppendingPathComponent:@"examples"];
		if (![[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil])
			return "";
		for (const auto &h : kBuiltInHeists)
			if (![@(h.json) writeToFile:[dir stringByAppendingPathComponent:[@(h.id) stringByAppendingPathExtension:@"json"]] atomically:YES
			                    encoding:NSUTF8StringEncoding error:nil])
				return "";
		return dir.UTF8String;
	}
}
