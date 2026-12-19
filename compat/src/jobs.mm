// GTA Online's jobs in the sandbox (2026-10-29, the user: "lets implement the races, deathmatches, survivals and contact
// missions for now"): a job's file read for the game (game batch 101, macport_jobs.cpp), and the job under way for the
// trainer's Jobs page (cheatmenu.mm, which lists them from jobs_catalogue.h). See macport_jobs.h.
#import <Foundation/Foundation.h>
#include <os/lock.h>
#include <string.h>
#include <string>

#include <macport/macport_jobs.h>

static id Get(id d, NSString *key) { return [d isKindOfClass:NSDictionary.class] ? ((NSDictionary *)d)[key] : nil; }
static NSArray *List(id d, NSString *key)
{
	id v = Get(d, key);
	return [v isKindOfClass:NSArray.class] ? v : @[];
}
static double Number(id v, double fallback) { return [v isKindOfClass:NSNumber.class] ? [v doubleValue] : fallback; }
static double At(NSArray *a, NSUInteger i, double fallback) { return i < a.count ? Number(a[i], fallback) : fallback; }
static NSString *TextAt(NSArray *a, NSUInteger i) { return i < a.count && [a[i] isKindOfClass:NSString.class] ? a[i] : @""; }
// {"x":..,"y":..,"z":..}; false for none (all zero)
static bool JsonPoint(id v, float *x, float *y, float *z)
{
	*x = (float)Number(Get(v, @"x"), 0);
	*y = (float)Number(Get(v, @"y"), 0);
	*z = (float)Number(Get(v, @"z"), 0);
	return *x != 0 || *y != 0 || *z != 0;
}
static void Copy(char *out, size_t size, NSString *text) { strlcpy(out, text.UTF8String ?: "", size); }

// An objective's number: the job's own, or -1 (99999 is the creator's "none")
static int Priority(NSArray *a, NSUInteger i, int rules)
{
	const int p = (int)At(a, i, -1);
	return p >= 0 && p < rules ? p : -1;
}

// Entities from a section (ene, veh, obj, weap): loc / head / model / gun / col / pri0 / rule0
static int Entities(id section, NSString *locKey, MacportJobEntity *out, int max, int rules)
{
	NSArray *loc = List(section, locKey), *head = List(section, @"head"), *model = List(section, @"model"),
	        *gun = List(section, @"gun"), *col = List(section, @"col"), *pri = List(section, @"pri0"), *rule = List(section, @"rule0"),
	        *type = List(section, @"type");
	int n = 0;
	for (NSUInteger i = 0; i < loc.count && n < max; i++)
	{
		MacportJobEntity &e = out[n];
		memset(&e, 0, sizeof(e));
		if (!JsonPoint(loc[i], &e.x, &e.y, &e.z)) continue;
		e.heading = (float)At(head, i, 0);
		e.model = (unsigned)(int)At(model.count ? model : type, i, 0);
		e.weapon = (unsigned)(int)At(gun, i, 0);
		e.colour = (int)At(col, i, -1);
		e.priority = Priority(pri, i, rules);
		e.rule = (int)At(rule, i, 0);
		n++;
	}
	return n;
}

extern "C" __attribute__((visibility("default"))) int compat_JobParse(const char *json, unsigned length, MacportJob *out)
{
	memset(out, 0, sizeof(*out));
	NSData *data = [NSData dataWithBytesNoCopy:(void *)json length:length freeWhenDone:NO];
	id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
	id m = Get(root, @"mission");
	id gen = Get(m, @"gen");
	if (!gen) return 0;
	out->type = (int)Number(Get(gen, @"type"), -1);
	out->subtype = (int)Number(Get(gen, @"subtype"), 0);
	Copy(out->name, sizeof(out->name), [Get(gen, @"nm") isKindOfClass:NSString.class] ? Get(gen, @"nm") : @"");
	out->minPlayers = (int)Number(Get(gen, @"min"), 1);
	out->maxPlayers = (int)Number(Get(gen, @"num"), 8);
	JsonPoint(Get(gen, @"start"), &out->start.x, &out->start.y, &out->start.z);
	id endcon = Get(m, @"endcon");
	float x, y, z;
	if (JsonPoint(List(endcon, @"stpos").firstObject, &x, &y, &z))	// the team's start
	{
		out->start = { x, y, z, (float)At(List(endcon, @"shd"), 0, 0) };
	}
	const int rules = MAX(0, MIN((int)At(List(endcon, @"nrl"), 0, 0), MPJ_RULES));	// deathmatches say -1
	// races: checkpoints and the grid
	id race = Get(m, @"race");
	out->raceType = (int)Number(Get(race, @"type"), 0);
	out->laps = (int)Number(Get(race, @"ptp"), 0) ? 0 : MAX(1, (int)Number(Get(race, @"lap"), 1));
	out->defaultClass = (int)Number(Get(race, @"icv"), 0);
	NSArray *chl = List(race, @"chl"), *chh = List(race, @"chh");
	for (NSUInteger i = 0; i < chl.count && out->checkpoints < MPJ_POINTS; i++)
		if (JsonPoint(chl[i], &x, &y, &z)) out->checkpoint[out->checkpoints++] = { x, y, z, (float)At(chh, i, 0) };
	id veh = Get(m, @"veh");
	if (out->type == 2)	// a race's vehicles are its grid
	{
		NSArray *loc = List(veh, @"loc"), *head = List(veh, @"head");
		for (NSUInteger i = 0; i < loc.count && out->grid < 16; i++)
			if (JsonPoint(loc[i], &x, &y, &z)) out->gridSlot[out->grid++] = { x, y, z, (float)At(head, i, 0) };
		if (!out->grid && JsonPoint(Get(race, @"grid"), &x, &y, &z))
			out->gridSlot[out->grid++] = { x, y, z, (float)Number(Get(race, @"head"), 0) };
		return 1;
	}
	id ene = Get(m, @"ene");
	if (out->type == 1)	// a deathmatch's peds are where players spawn
	{
		NSArray *loc = List(ene, @"loc"), *head = List(ene, @"head");
		for (NSUInteger i = 0; i < loc.count && out->spawns < MPJ_POINTS; i++)
			if (JsonPoint(loc[i], &x, &y, &z)) out->spawn[out->spawns++] = { x, y, z, (float)At(head, i, 0) };
	}
	else
		out->peds = Entities(ene, @"loc", out->ped, MPJ_PEDS, rules);
	out->vehicles = Entities(veh, @"loc", out->vehicle, MPJ_VEHICLES, rules);
	out->objects = Entities(Get(m, @"obj"), @"loc", out->object, MPJ_OBJECTS, rules);
	out->pickups = Entities(Get(m, @"weap"), @"loc", out->pickup, MPJ_PICKUPS, rules);
	// go-to locations: loc0 / pri0 / rl0 / sz0
	id go = Get(m, @"goto");
	NSArray *loc = List(go, @"loc0"), *pri = List(go, @"pri0"), *rl = List(go, @"rl0"), *sz = List(go, @"sz0");
	for (NSUInteger i = 0; i < loc.count && out->gotos < MPJ_GOTOS; i++)
	{
		MacportJobEntity &e = out->go[out->gotos];
		memset(&e, 0, sizeof(e));
		if (!JsonPoint(loc[i], &e.x, &e.y, &e.z)) continue;
		e.priority = Priority(pri, i, rules);
		e.rule = (int)At(rl, i, 4);
		e.radius = (float)At(sz, i, 0);
		out->areaRadius = MAX(out->areaRadius, e.radius);
		out->gotos++;
	}
	// a contact mission's objectives, by number
	NSArray *txt = List(endcon, @"txt0"), *deliver = List(endcon, @"txt10"), *target = List(endcon, @"txt30"),
	        *drop = List(endcon, @"dpos0"), *dropRadius = List(endcon, @"drpr0");
	out->rules = rules;
	for (int i = 0; i < rules; i++)
	{
		MacportJobRule &r = out->rule[i];
		Copy(r.text, sizeof(r.text), TextAt(txt, (NSUInteger)i));
		Copy(r.deliver, sizeof(r.deliver), TextAt(deliver, (NSUInteger)i));
		Copy(r.target, sizeof(r.target), TextAt(target, (NSUInteger)i));
		if ((NSUInteger)i < drop.count && JsonPoint(drop[(NSUInteger)i], &r.dropX, &r.dropY, &r.dropZ))
			r.dropRadius = MAX(3.0f, (float)At(dropRadius, (NSUInteger)i, 3));
	}
	return 1;
}

// ---- the job under way (the game says), for the trainer
static os_unfair_lock s_lock = OS_UNFAIR_LOCK_INIT;
static std::string s_status;
extern "C" __attribute__((visibility("default"))) void compat_JobSetStatus(const char *status)
{
	os_unfair_lock_lock(&s_lock);
	s_status = status ? status : "";
	os_unfair_lock_unlock(&s_lock);
}
std::string online_job_status()	// cheatmenu.mm
{
	os_unfair_lock_lock(&s_lock);
	const std::string s = s_status;
	os_unfair_lock_unlock(&s_lock);
	return s;
}
