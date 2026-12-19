// The character creator's clothes by name (2026-10-29, game batch 100): the items the game named for the model
// (compat_OnlineSetApparel: GTA Online's shop names, the base game's and every pack's), each slot's sorted by
// drawable then texture. online.mm keeps them; creator_model.h's apparel rows read them.
#pragma once
#include <macport/macport_online.h>
#include <memory>
#include <string>
#include <vector>

struct CRApparelItem
{
	int drawable, texture;
	std::string pack;	// "" the base game
	std::string name;
};
struct CRApparel
{
	std::vector<CRApparelItem> slots[MPO_COMPONENTS + MPO_PROPS];	// props at 12 + anchor
};

// online.mm: the model's list (empty before the game sent it); a snapshot that the game's next list replaces
std::shared_ptr<const CRApparel> online_apparel(int female);
