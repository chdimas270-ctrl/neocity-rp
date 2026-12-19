// Heists in the GTA Online sandbox (2026-10-31, game batch 107): the trainer's list (heists.mm)
#pragma once
#include <string>
#include <vector>

struct HeistInfo { std::string id, name, description; int steps; bool custom; };
std::vector<HeistInfo> heist_list();
std::string heist_write_examples();
