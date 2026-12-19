// The character creator's pages and rows (2026-10-29, game batch 99): what the iOS panel (creator_ios.mm) and the
// Mac's (creator_mac.mm) show and change. They edit the creator's working copy in online.mm, whose items are this
// device's global numbers; the game turns them into DLC pack + item numbers when the character is saved.
// GTA Online's creator laid out the same way: Heritage (the parents), Features, Appearance, Apparel.
#pragma once
#include <macport/macport_online.h>
#include "online.h"	// 2026-11-07: online_fit_name (the name field)
#include "creator_apparel.h"
#include <algorithm>
#include <ctype.h>
#include <functional>
#include <string>
#include <vector>
#include <stdlib.h>
#include <strings.h>

// online.mm
bool online_creator_get(MacportOnlineChar *c, bool *firstTime);
void online_creator_set(const MacportOnlineChar *c);
void online_creator_view(int view, float turn);
void online_creator_finish(bool save);
void online_creator_panel(float fraction);	// the panel's share of the screen's width, from the left
int online_count(int female, int slot);
int online_texture_count(int slot);
int online_overlay_count(int overlay);
int online_colour_count(bool makeup);
void online_set_creator_hook(void (*hook)(bool firstTime));

enum CRKind { CR_SEX, CR_STEP, CR_SLIDER };
struct CRChoice { std::string section, title; int value; };	// a pick in a row's list (its section: the pack)
struct CRRow
{
	CRKind kind;
	std::string title;
	std::function<int(const MacportOnlineChar &)> get;		// CR_STEP, CR_SEX
	std::function<void(MacportOnlineChar &, int)> set;
	std::function<int(const MacportOnlineChar &)> lo, hi;	// CR_STEP: the range, both ends in
	std::function<std::string(const MacportOnlineChar &, int)> label;
	std::function<float(const MacportOnlineChar &)> getF;	// CR_SLIDER
	std::function<void(MacportOnlineChar &, float)> setF;
	float minF = 0, maxF = 1;
	std::string leftText, rightText;						// CR_SLIDER: what its ends mean
	// batch 100, the clothes by name: a CR_STEP whose value is a name (the whole width under its title, its place
	// "12 of 160" beside the title) and that lists its choices when the name is clicked or tapped
	bool wide = false;
	std::function<std::vector<CRChoice>(const MacportOnlineChar &)> choices;
};
struct CRPage { std::string title; std::vector<CRRow> rows; };

// The parents' heads and the names GTA Online gives them
static const int kCRMothers[] = { 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 45 };
static const char *const kCRMotherNames[] = { "Hannah", "Aubrey", "Jasmine", "Gisele", "Amelia", "Isabella", "Zoe", "Ava",
	"Camila", "Violet", "Sophia", "Evelyn", "Nicole", "Ashley", "Grace", "Brianna", "Natalie", "Olivia", "Elizabeth",
	"Charlotte", "Emma", "Misty" };
static const int kCRFathers[] = { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 42, 43, 44 };
static const char *const kCRFatherNames[] = { "Benjamin", "Daniel", "Joshua", "Noah", "Andrew", "Juan", "Alex", "Isaac",
	"Evan", "Ethan", "Vincent", "Angel", "Diego", "Adrian", "Gabriel", "Michael", "Santiago", "Kevin", "Louis", "Samuel",
	"Anthony", "Claude", "Niko", "John" };
static const char *const kCRFeatures[MPO_FEATURES] = { "Nose width", "Nose peak height", "Nose peak length",
	"Nose bone height", "Nose peak lowering", "Nose bone twist", "Eyebrow height", "Eyebrow depth", "Cheekbone height",
	"Cheekbone width", "Cheek width", "Eye opening", "Lip thickness", "Jaw bone width", "Jaw bone depth", "Chin height",
	"Chin depth", "Chin width", "Chin hole size", "Neck thickness" };
static const char *const kCRFeatureEnds[MPO_FEATURES][2] = { { "Narrow", "Wide" }, { "Up", "Down" }, { "Long", "Short" },
	{ "Crooked", "Curved" }, { "Up", "Down" }, { "Left", "Right" }, { "Up", "Down" }, { "In", "Out" }, { "Up", "Down" },
	{ "In", "Out" }, { "Puffed", "Gaunt" }, { "Open", "Squint" }, { "Thick", "Thin" }, { "Narrow", "Wide" },
	{ "Round", "Square" }, { "Up", "Down" }, { "In", "Out" }, { "Narrow", "Wide" }, { "Simple", "Bum" },
	{ "Thin", "Thick" } };

template <size_t N> static int CRIndexOf(const int (&list)[N], int v)
{
	for (size_t i = 0; i < N; i++)
		if (list[i] == v)
			return (int)i;
	return 0;
}
static std::string CRNumber(int v, int count) { return std::to_string(v + 1) + " of " + std::to_string(count < 1 ? 1 : count); }

// A list of styles, item numbers or colours
static CRRow CRStep(const std::string &title, std::function<int(const MacportOnlineChar &)> get, std::function<void(MacportOnlineChar &, int)> set,
                    std::function<int(const MacportOnlineChar &)> lo, std::function<int(const MacportOnlineChar &)> hi,
                    std::function<std::string(const MacportOnlineChar &, int)> label = nullptr)
{
	CRRow r;
	r.kind = CR_STEP;
	r.title = title;
	r.get = get;
	r.set = set;
	r.lo = lo;
	r.hi = hi;
	r.label = label ? label : [hi](const MacportOnlineChar &c, int v) { return v < 0 ? std::string("None") : CRNumber(v, hi(c) + 1); };
	return r;
}
static CRRow CRSlider(const std::string &title, std::function<float(const MacportOnlineChar &)> get, std::function<void(MacportOnlineChar &, float)> set,
                      float minF, float maxF, const std::string &left, const std::string &right)
{
	CRRow r;
	r.kind = CR_SLIDER;
	r.title = title;
	r.getF = get;
	r.setF = set;
	r.minF = minF;
	r.maxF = maxF;
	r.leftText = left;
	r.rightText = right;
	return r;
}

// A head overlay: its style (or none), how strong, and its colour when it has one (ramp 1 hair, 2 make-up)
static void CROverlay(std::vector<CRRow> &rows, const std::string &title, int slot, int ramp)
{
	rows.push_back(CRStep(title,
		[slot](const MacportOnlineChar &c) { return c.overlays[slot].index == 255 ? -1 : c.overlays[slot].index; },
		[slot](MacportOnlineChar &c, int v) { c.overlays[slot].index = v < 0 ? 255 : v; if (c.overlays[slot].opacity <= 0.0f) c.overlays[slot].opacity = 1.0f; },
		[](const MacportOnlineChar &) { return -1; },
		[slot](const MacportOnlineChar &) { return online_overlay_count(slot) - 1; }));
	rows.push_back(CRSlider(title + " opacity", [slot](const MacportOnlineChar &c) { return c.overlays[slot].opacity; },
		[slot](MacportOnlineChar &c, float v) { c.overlays[slot].opacity = v; }, 0.0f, 1.0f, "Faint", "Full"));
	if (ramp)
		rows.push_back(CRStep(title + " colour", [slot](const MacportOnlineChar &c) { return c.overlays[slot].colour; },
			[slot](MacportOnlineChar &c, int v) { c.overlays[slot].colour = v; c.overlays[slot].colour2 = v; },
			[](const MacportOnlineChar &) { return 0; }, [ramp](const MacportOnlineChar &) { return online_colour_count(ramp == 2) - 1; }));
}

// ---- the clothes by name (batch 100) ----
// What the game named for a slot (GTA Online's shop names): an item is a drawable (its style: "Track Jacket") in one
// of its textures (its design: "Gray Track Jacket"). A style's name is the most words most of its designs' names
// share (three in five): at their end ("Gray Track Jacket", "Blue Track Jacket": "Track Jacket"), else at their start
// (hair's "Buzzcut Dark Brown", "Buzzcut Light Brown": "Buzzcut"), else its first design's name. Items without a
// name keep a number.
static std::vector<std::string> CRWords(const std::string &s)
{
	std::vector<std::string> words;
	size_t at = 0;
	while (at < s.size())
	{
		const size_t sp = s.find(' ', at);
		if (sp != at)
			words.push_back(s.substr(at, sp == std::string::npos ? std::string::npos : sp - at));
		if (sp == std::string::npos)
			break;
		at = sp + 1;
	}
	return words;
}
static std::string CRJoin(const std::vector<std::string> &w, size_t from, size_t to)
{
	std::string s;
	for (size_t i = from; i < to; i++)
		s += (i > from ? " " : "") + w[i];
	return s;
}
static std::pair<std::vector<CRApparelItem>::const_iterator, std::vector<CRApparelItem>::const_iterator>
CRDesigns(const std::vector<CRApparelItem> &items, int drawable)
{
	return std::equal_range(items.begin(), items.end(), CRApparelItem{ drawable, 0, "", "" },
		[](const CRApparelItem &a, const CRApparelItem &b) { return a.drawable < b.drawable; });
}
static std::string CRStyleName(const std::vector<CRApparelItem> &items, int drawable)
{
	const auto range = CRDesigns(items, drawable);
	if (range.first == range.second)
		return "";
	std::vector<std::vector<std::string>> names;
	for (auto it = range.first; it != range.second; ++it)
		names.push_back(CRWords(it->name));
	if (names.size() == 1)
		return range.first->name;
	const size_t need = std::max<size_t>(2, (names.size() * 3 + 4) / 5);
	std::string best;
	size_t bestWords = 0, bestCount = 0;
	for (int end = 1; end >= 0; end--)	// the end first: a tie goes to it
		for (const auto &w : names)
			for (size_t k = 1; k <= w.size(); k++)
			{
				if (k < bestWords)
					continue;
				size_t count = 0;
				for (const auto &v : names)
					if (v.size() >= k && std::equal(w.begin() + (end ? w.size() - k : 0), w.begin() + (end ? w.size() : k), v.begin() + (end ? v.size() - k : 0)))
						count++;
				if (count >= need && (k > bestWords || count > bestCount))
				{
					best = end ? CRJoin(w, w.size() - k, w.size()) : CRJoin(w, 0, k);
					bestWords = k;
					bestCount = count;
				}
			}
	return bestWords ? best : range.first->name;
}
static std::string CRDesignName(const std::vector<CRApparelItem> &items, int drawable, int texture)
{
	const auto range = CRDesigns(items, drawable);
	for (auto it = range.first; it != range.second; ++it)
		if (it->texture == texture)
			return it->name;
	return "";
}
// a pack's part of its DLC name as a section title: "" the base game, "beach" Beach, "business2" Business 2.
// 2026-10-29: the later packs (the mods folder's online packs) are named "mp_m_luxe_01", "mp_f_bikerdlc_01", "apt01":
// their GTA Online updates' names, else their own part ("mp_m_gunrunning_01" Gunrunning)
static std::string CRPackTitle(const std::string &pack)
{
	if (pack.empty())
		return "GTA V";
	std::string t = pack;
	if (t.size() > 5 && (!strncasecmp(t.c_str(), "mp_m_", 5) || !strncasecmp(t.c_str(), "mp_f_", 5)))
		t = t.substr(5);
	std::string lower = t;
	for (char &ch : lower)
		ch = (char)tolower((unsigned char)ch);
	static const struct { const char *pack, *title; } s_updates[] = {
		{ "luxe_01", "Ill-Gotten Gains" }, { "luxe_02", "Ill-Gotten Gains 2" }, { "lowrider_01", "Lowriders" },
		{ "lowrider_02", "Lowriders 2" }, { "apt01", "Executives & Criminals" }, { "apt_01", "Executives & Criminals" },
		{ "xmas_03", "Festive Surprise 2015" }, { "valentines_02", "Be My Valentine 2016" }, { "executive_01", "Finance and Felony" },
		{ "stunt_01", "Cunning Stunts" }, { "bikerdlc_01", "Bikers" }, { "january2016", "January 2016" }, { "halloween", "Halloween" },
		{ "importexport_01", "Import/Export" }, { "gunrunning_01", "Gunrunning" }, { "smuggler_01", "Smuggler's Run" },
		{ "christmas2017_01", "The Doomsday Heist" }, { "assault_01", "Southern SA Super Sport" }, { "battle_01", "After Hours" },
		{ "arena_01", "Arena War" }, { "vinewood_01", "The Diamond Casino" }, { "heist3_01", "The Diamond Casino Heist" },
		{ "sum_01", "Los Santos Summer Special" }, { "heist4_01", "The Cayo Perico Heist" }, { "tuner_01", "Los Santos Tuners" },
		{ "security_01", "The Contract" },
	};
	for (const auto &u : s_updates)
		if (lower == u.pack)
			return u.title;
	if (lower.size() > 3 && lower.compare(lower.size() - 3, 3, "_01") == 0)
		t.erase(t.size() - 3);	// the first of a name: no number
	else if (lower.size() > 3 && lower.compare(lower.size() - 3, 2, "_0") == 0)
		t.erase(t.size() - 2, 1);	// "_02" -> "_2" (a space below)
	for (const char *dlc : { "dlc", "DLC" })
		if (t.size() > 3 && t.compare(t.size() - 3, 3, dlc) == 0)
			t.erase(t.size() - 3);
	if (t.size() > 2 && !strncasecmp(t.c_str(), "mp", 2) && isalpha((unsigned char)t[2]))
		t = t.substr(2);
	t[0] = (char)toupper((unsigned char)t[0]);
	const size_t digits = t.find_last_not_of("0123456789");
	if (digits != std::string::npos && digits + 1 < t.size() && t[digits] != '_')
		t.insert(digits + 1, " ");
	for (char &ch : t)
		if (ch == '_')
			ch = ' ';
	return t;
}

// A piece of clothing (components 0..11; props as slot 12 + anchor, -1 none): its style and its design, by the names
// the game sent for the slot when it has them (named: false keeps the numbers: the arms, which the tops decide).
// unnamed: what an item without a name is called ("Unnamed 3"; the bags' "Bag 3", whose 0 is none)
static void CRItem(std::vector<CRRow> &rows, const std::string &title, int slot, bool prop, bool named = true,
                   const std::string &unnamed = "Unnamed")
{
	const bool zeroIsNone = unnamed != "Unnamed";	// the bags: drawable 0 is no bag
	auto unnamedName = [=](int d) { return zeroIsNone ? (d <= 0 ? std::string("None") : unnamed + " " + std::to_string(d)) : unnamed + " " + std::to_string(d + 1); };
	const int anchor = slot, list = prop ? MPO_COMPONENTS + anchor : slot;
	CRRow style = CRStep(title,
		[=](const MacportOnlineChar &c) { return prop ? c.props[anchor].index : c.comps[slot].index; },
		[=](MacportOnlineChar &c, int v) {
			if (prop) { c.props[anchor].index = v; c.props[anchor].texture = 0; }
			else { c.comps[slot].index = v; c.comps[slot].texture = 0; }
			// the first named design of the style, as a shop shows it first
			const auto items = online_apparel(c.female);
			const auto range = CRDesigns(items->slots[list], v);
			if (range.first != range.second)
				(prop ? c.props[anchor] : c.comps[slot]).texture = range.first->texture;
		},
		[=](const MacportOnlineChar &) { return prop ? -1 : 0; },
		[=](const MacportOnlineChar &c) { return online_count(c.female, list) - 1; });
	CRRow design = CRStep(title + " design",
		[=](const MacportOnlineChar &c) { return prop ? c.props[anchor].texture : c.comps[slot].texture; },
		[=](MacportOnlineChar &c, int v) { if (prop) c.props[anchor].texture = v; else c.comps[slot].texture = v; },
		[](const MacportOnlineChar &) { return 0; },
		[=](const MacportOnlineChar &) { return online_texture_count(list) - 1; });
	if (named && (!online_apparel(0)->slots[list].empty() || !online_apparel(1)->slots[list].empty()))
	{
		style.wide = design.wide = true;
		style.label = [=](const MacportOnlineChar &c, int v) {
			if (v < 0)
				return std::string("None");
			const std::string name = CRStyleName(online_apparel(c.female)->slots[list], v);
			return name.empty() ? unnamedName(v) : name;
		};
		design.label = [=](const MacportOnlineChar &c, int v) {
			const int drawable = prop ? c.props[anchor].index : c.comps[slot].index;
			const std::string name = drawable < 0 ? "" : CRDesignName(online_apparel(c.female)->slots[list], drawable, v);
			return name.empty() ? "Design " + std::to_string(v + 1) : name;
		};
		// the list: the styles by pack (the base game first, as the game numbers them), the unnamed ones last
		style.choices = [=](const MacportOnlineChar &c) {
			const auto items = online_apparel(c.female);
			const std::vector<CRApparelItem> &v = items->slots[list];
			std::vector<CRChoice> out, unnamedList;
			if (prop)
				out.push_back({ "", "None", -1 });
			const int n = online_count(c.female, list);
			for (int d = 0; d < n; d++)
			{
				const auto range = CRDesigns(v, d);
				if (range.first == range.second)
					(zeroIsNone && d == 0 ? out : unnamedList).push_back({ zeroIsNone ? (d == 0 ? "" : unnamed + "s") : "Unnamed", unnamedName(d), d });
				else
					out.push_back({ CRPackTitle(range.first->pack), CRStyleName(v, d), d });
			}
			out.insert(out.end(), unnamedList.begin(), unnamedList.end());
			return out;
		};
		const auto designLabel = design.label;
		design.choices = [=](const MacportOnlineChar &c) {
			std::vector<CRChoice> out;
			for (int t = 0, n = online_texture_count(list); t < n; t++)
				out.push_back({ "", designLabel(c, t), t });
			return out;
		};
	}
	rows.push_back(style);
	rows.push_back(design);
}

static std::vector<CRPage> CreatorPages(bool female)
{
	std::vector<CRPage> pages;
	{
		CRPage p{ "Heritage", {} };
		CRRow sex;
		sex.kind = CR_SEX;
		sex.title = "Sex";
		sex.get = [](const MacportOnlineChar &c) { return c.female; };
		sex.set = [](MacportOnlineChar &c, int v) { c.female = v; };
		p.rows.push_back(sex);
		p.rows.push_back(CRStep("Mother", [](const MacportOnlineChar &c) { return CRIndexOf(kCRMothers, c.mother); },
			[](MacportOnlineChar &c, int v) { c.mother = kCRMothers[v]; }, [](const MacportOnlineChar &) { return 0; },
			[](const MacportOnlineChar &) { return (int)(sizeof(kCRMothers) / sizeof(int)) - 1; },
			[](const MacportOnlineChar &, int v) { return std::string(kCRMotherNames[v]); }));
		p.rows.push_back(CRStep("Father", [](const MacportOnlineChar &c) { return CRIndexOf(kCRFathers, c.father); },
			[](MacportOnlineChar &c, int v) { c.father = kCRFathers[v]; }, [](const MacportOnlineChar &) { return 0; },
			[](const MacportOnlineChar &) { return (int)(sizeof(kCRFathers) / sizeof(int)) - 1; },
			[](const MacportOnlineChar &, int v) { return std::string(kCRFatherNames[v]); }));
		// the blend: 0 is all the first head (here the mother), 1 all the second
		p.rows.push_back(CRSlider("Resemblance", [](const MacportOnlineChar &c) { return c.resemblance; },
			[](MacportOnlineChar &c, float v) { c.resemblance = v; }, 0.0f, 1.0f, "Mother", "Father"));
		p.rows.push_back(CRSlider("Skin tone", [](const MacportOnlineChar &c) { return c.skinTone; },
			[](MacportOnlineChar &c, float v) { c.skinTone = v; }, 0.0f, 1.0f, "Mother", "Father"));
		pages.push_back(p);
	}
	{
		CRPage p{ "Features", {} };
		for (int i = 0; i < MPO_FEATURES; i++)
			p.rows.push_back(CRSlider(kCRFeatures[i], [i](const MacportOnlineChar &c) { return c.features[i]; },
				[i](MacportOnlineChar &c, float v) { c.features[i] = v; }, -1.0f, 1.0f, kCRFeatureEnds[i][0], kCRFeatureEnds[i][1]));
		pages.push_back(p);
	}
	{
		CRPage p{ "Appearance", {} };
		CRItem(p.rows, "Hair", 2, false);
		p.rows.pop_back();	// a hair's textures are its colours (below)
		p.rows.push_back(CRStep("Hair colour", [](const MacportOnlineChar &c) { return c.hairColour; },
			[](MacportOnlineChar &c, int v) { c.hairColour = v; }, [](const MacportOnlineChar &) { return 0; },
			[](const MacportOnlineChar &) { return online_colour_count(false) - 1; }));
		p.rows.push_back(CRStep("Highlights", [](const MacportOnlineChar &c) { return c.hairHighlight; },
			[](MacportOnlineChar &c, int v) { c.hairHighlight = v; }, [](const MacportOnlineChar &) { return 0; },
			[](const MacportOnlineChar &) { return online_colour_count(false) - 1; }));
		CROverlay(p.rows, "Eyebrows", 2, 1);
		if (!female)
			CROverlay(p.rows, "Facial hair", 1, 1);
		p.rows.push_back(CRStep("Eye colour", [](const MacportOnlineChar &c) { return c.eyeColour; },
			[](MacportOnlineChar &c, int v) { c.eyeColour = v; }, [](const MacportOnlineChar &) { return 0; },
			[](const MacportOnlineChar &) { return 31; }));
		CROverlay(p.rows, "Skin blemishes", 0, 0);
		CROverlay(p.rows, "Skin aging", 3, 0);
		CROverlay(p.rows, "Skin complexion", 6, 0);
		CROverlay(p.rows, "Moles and freckles", 9, 0);
		CROverlay(p.rows, "Skin damage", 7, 0);
		CROverlay(p.rows, "Make-up", 4, 0);
		CROverlay(p.rows, "Blusher", 5, 2);
		CROverlay(p.rows, "Lipstick", 8, 2);
		if (!female)
			CROverlay(p.rows, "Chest hair", 10, 1);
		pages.push_back(p);
	}
	{
		CRPage p{ "Apparel", {} };
		CRItem(p.rows, "Top", 11, false);
		CRItem(p.rows, "Undershirt", 8, false);
		CRItem(p.rows, "Arms", 3, false, false);
		CRItem(p.rows, "Pants", 4, false);
		CRItem(p.rows, "Shoes", 6, false);
		CRItem(p.rows, "Accessories", 7, false);
		CRItem(p.rows, "Mask", 1, false);
		// 2026-10-29 (the user: "is there duffle bags to add to my character?"): the bags slot. The game's own are parachute
		// packs (plain, flags) that no shop names, so they're numbered; the online add-on packs' (the Heists' duffel bags) come
		// by their packs' names when those have them
		CRItem(p.rows, "Bag", 5, false, true, "Bag");
		if (!p.rows[p.rows.size() - 2].wide)	// no pack names them: a stepper, "None", "Bag 1", ...
			p.rows[p.rows.size() - 2].label = [](const MacportOnlineChar &, int v) { return v <= 0 ? std::string("None") : "Bag " + std::to_string(v); };
		CRItem(p.rows, "Hat", 0, true);
		CRItem(p.rows, "Glasses", 1, true);
		CRItem(p.rows, "Watch", 6, true);
		pages.push_back(p);
	}
	return pages;
}

// Someone new: random parents and blend, a few features, hair and colours from the natural ones
static void CreatorRandomize(MacportOnlineChar &c)
{
	auto pick = [](int n) { return n > 0 ? (int)arc4random_uniform((uint32_t)n) : 0; };
	auto rnd = [](float lo, float hi) { return lo + (hi - lo) * (arc4random_uniform(1001) / 1000.0f); };
	c.mother = kCRMothers[pick((int)(sizeof(kCRMothers) / sizeof(int)))];
	c.father = kCRFathers[pick((int)(sizeof(kCRFathers) / sizeof(int)))];
	c.resemblance = c.female ? rnd(0.0f, 0.6f) : rnd(0.4f, 1.0f);
	c.skinTone = rnd(0.0f, 1.0f);
	for (int i = 0; i < MPO_FEATURES; i++)
		c.features[i] = arc4random_uniform(3) ? rnd(-0.35f, 0.35f) : 0.0f;
	c.eyeColour = pick(8);
	c.hairColour = pick(20);
	c.hairHighlight = arc4random_uniform(4) ? c.hairColour : pick(20);
	if (const int n = online_count(c.female, 2))
		c.comps[2].index = 1 + pick(n > 20 ? 20 : n - 1);
	c.overlays[2].index = pick(online_overlay_count(2) > 0 ? online_overlay_count(2) : 1);
	c.overlays[2].opacity = rnd(0.6f, 1.0f);
	c.overlays[2].colour = c.overlays[2].colour2 = c.hairColour;
	if (!c.female)
	{
		const bool beard = arc4random_uniform(2);
		c.overlays[1].index = beard ? pick(online_overlay_count(1) > 0 ? online_overlay_count(1) : 1) : 255;
		c.overlays[1].opacity = rnd(0.5f, 1.0f);
		c.overlays[1].colour = c.overlays[1].colour2 = c.hairColour;
	}
	c.overlays[3].index = arc4random_uniform(3) ? 255 : pick(online_overlay_count(3) > 0 ? online_overlay_count(3) : 1);
	c.overlays[3].opacity = rnd(0.2f, 0.7f);
	c.overlays[9].index = arc4random_uniform(3) ? 255 : pick(online_overlay_count(9) > 0 ? online_overlay_count(9) : 1);
	c.overlays[9].opacity = rnd(0.2f, 0.8f);
}
