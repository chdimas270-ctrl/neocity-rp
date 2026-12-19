// Map placements from the mods folder (2026-10-30, game batch 104: macport_placements.cpp puts them in the world).
// Community maps made with Map Editor (Guadmaz's: <Map><Objects><MapObject>, the props, people and cars it places, and
// <RemoveFromWorld>, the map's objects it takes away) or Menyoo (<SpoonerPlacements><Placement>) are .xml files that a
// Script Hook V .NET script loads on the PC. Here a folder of the mods folder holding such files (IMPORT MOD makes
// mods/<name>/placements.xml and its mod.json; a name starting with _ or . is switched off) is read once, as the game
// asks for it, into lines (tabs between fields):
//   O <type 0 prop, 1 ped, 2 vehicle> <model hash> <x> <y> <z> <pitch> <roll> <yaw> <qx> <qy> <qz> <qw> <flags>
//     <colour 1> <colour 2> <action> <relationship> <weapon> <file>
//     flags: 1 dynamic (physics), 2 a door, 4 sirens on, 8 a quaternion given (else the angles)
//   H <model hash> <x> <y> <z>        a map object hidden
#import <Foundation/Foundation.h>
#include <string>
#include <unistd.h>
#include <vector>

namespace {
struct PlNode
{
	std::string tag, text;
	std::vector<PlNode> kids;
	const PlNode *Kid(const char *name) const
	{
		for (const PlNode &k : kids)
			if (!strcasecmp(k.tag.c_str(), name)) return &k;
		return nullptr;
	}
	std::string Text(const char *name) const
	{
		const PlNode *k = Kid(name);
		if (!k) return "";
		const size_t a = k->text.find_first_not_of(" \t\r\n"), b = k->text.find_last_not_of(" \t\r\n");
		return a == std::string::npos ? "" : k->text.substr(a, b - a + 1);
	}
	double Num(const char *name) const { return atof(Text(name).c_str()); }
	bool Yes(const char *name) const { return !strcasecmp(Text(name).c_str(), "true"); }
};
}

@interface PlReader : NSObject <NSXMLParserDelegate>
@end
@implementation PlReader
{
@public
	PlNode _root;
	std::vector<PlNode *> _open;
}
- (void)parser:(NSXMLParser *)parser didStartElement:(NSString *)name namespaceURI:(NSString *)ns qualifiedName:(NSString *)q attributes:(NSDictionary *)attrs
{
	PlNode *at = _open.empty() ? &_root : _open.back();
	if (_open.empty()) { _root.tag = name.UTF8String; _open.push_back(&_root); return; }
	at->kids.push_back(PlNode());
	at->kids.back().tag = name.UTF8String;
	_open.push_back(&at->kids.back());
}
- (void)parser:(NSXMLParser *)parser didEndElement:(NSString *)name namespaceURI:(NSString *)ns qualifiedName:(NSString *)q
{
	if (!_open.empty()) _open.pop_back();
}
- (void)parser:(NSXMLParser *)parser foundCharacters:(NSString *)s
{
	if (!_open.empty()) _open.back()->text += s.UTF8String;
}
@end

// A model's hash as the files give it: Map Editor's signed decimal, Menyoo's 0x hex
static unsigned PlHash(const std::string &s)
{
	if (s.size() > 2 && s[0] == '0' && (s[1] == 'x' || s[1] == 'X')) return (unsigned)strtoul(s.c_str() + 2, nullptr, 16);
	return (unsigned)strtoll(s.c_str(), nullptr, 10);
}
static std::string PlClean(std::string s)	// a field: no tabs or line breaks
{
	for (char &c : s) if (c == '\t' || c == '\n' || c == '\r') c = ' ';
	return s;
}
static void PlObject(std::string &out, int type, unsigned model, const PlNode &pos, double pitch, double roll, double yaw, const PlNode *quat,
                     int flags, int c1, int c2, const std::string &action, const std::string &relationship, const std::string &weapon, const std::string &file)
{
	double q[4] = { 0, 0, 0, 0 };
	if (quat)
	{
		q[0] = quat->Num("X"); q[1] = quat->Num("Y"); q[2] = quat->Num("Z"); q[3] = quat->Num("W");
		if (q[0] || q[1] || q[2] || q[3]) flags |= 8;
	}
	char line[512];
	snprintf(line, sizeof(line), "O\t%d\t%u\t%.4f\t%.4f\t%.4f\t%.3f\t%.3f\t%.3f\t%.6f\t%.6f\t%.6f\t%.6f\t%d\t%d\t%d\t%s\t%s\t%s\t%s\n", type, model,
	         pos.Num("X"), pos.Num("Y"), pos.Num("Z"), pitch, roll, yaw, q[0], q[1], q[2], q[3], flags, c1, c2,
	         PlClean(action).c_str(), PlClean(relationship).c_str(), PlClean(weapon).c_str(), PlClean(file).c_str());
	out += line;
}
// One file's lines; the number of placements and hides read
static int PlFile(NSString *path, std::string &out)
{
	NSXMLParser *parser = [[NSXMLParser alloc] initWithData:[NSData dataWithContentsOfFile:path] ?: [NSData data]];
	PlReader *reader = [PlReader new];
	parser.delegate = reader;
	if (![parser parse]) return 0;
	const PlNode &root = reader->_root;
	const std::string file = path.lastPathComponent.UTF8String ?: "";
	int n = 0;
	if (!strcasecmp(root.tag.c_str(), "Map"))	// Map Editor
	{
		if (const PlNode *objects = root.Kid("Objects"))
			for (const PlNode &o : objects->kids)
			{
				const PlNode *pos = o.Kid("Position"), *rot = o.Kid("Rotation");
				if (!pos) continue;
				const std::string kind = o.Text("Type");
				const int type = !strcasecmp(kind.c_str(), "Ped") ? 1 : !strcasecmp(kind.c_str(), "Vehicle") ? 2 : !strcasecmp(kind.c_str(), "Prop") ? 0 : -1;
				if (type < 0) continue;	// pickups, markers: not here
				const int flags = (o.Yes("Dynamic") ? 1 : 0) | (o.Yes("Door") ? 2 : 0) | (o.Yes("SirensActive") ? 4 : 0);
				PlObject(out, type, PlHash(o.Text("Hash")), *pos, rot ? rot->Num("X") : 0, rot ? rot->Num("Y") : 0, rot ? rot->Num("Z") : 0, o.Kid("Quaternion"),
				         flags, atoi(o.Text("PrimaryColor").c_str()), atoi(o.Text("SecondaryColor").c_str()), o.Text("Action"), o.Text("Relationship"),
				         o.Text("Weapon"), file);
				n++;
			}
		if (const PlNode *removed = root.Kid("RemoveFromWorld"))
			for (const PlNode &o : removed->kids)
				if (const PlNode *pos = o.Kid("Position"))
				{
					char line[160];
					snprintf(line, sizeof(line), "H\t%u\t%.4f\t%.4f\t%.4f\n", PlHash(o.Text("Hash")), pos->Num("X"), pos->Num("Y"), pos->Num("Z"));
					out += line;
					n++;
				}
	}
	else if (!strcasecmp(root.tag.c_str(), "SpoonerPlacements"))	// Menyoo
		for (const PlNode &p : root.kids)
		{
			if (strcasecmp(p.tag.c_str(), "Placement")) continue;
			const PlNode *pr = p.Kid("PositionRotation");
			if (!pr) continue;
			const int kind = atoi(p.Text("Type").c_str());	// 1 ped, 2 vehicle, 3 prop
			const int type = kind == 1 ? 1 : kind == 2 ? 2 : 0;
			const int flags = (p.Yes("Dynamic") && !p.Yes("FrozenPos") ? 1 : 0);
			std::string action;
			int c1 = 0, c2 = 0;
			if (const PlNode *ped = p.Kid("PedProperties"))
				if (ped->Yes("ScenarioActive")) action = ped->Text("ScenarioName");
			if (const PlNode *veh = p.Kid("VehicleProperties"))
				if (const PlNode *col = veh->Kid("Colours")) { c1 = atoi(col->Text("Primary").c_str()); c2 = atoi(col->Text("Secondary").c_str()); }
			PlObject(out, type, PlHash(p.Text("ModelHash")), *pr, pr->Num("Pitch"), pr->Num("Roll"), pr->Num("Yaw"), nullptr, flags, c1, c2, action, "", "", file);
			n++;
		}
	return n;
}

// The mods folder's placements, read the first time the game asks (once a run); "" when there are none
extern "C" __attribute__((visibility("default"))) const char *compat_MapPlacements(void)
{
	static std::string s_out;
	static bool s_read = false;
	if (s_read) return s_out.c_str();
	s_read = true;
	@autoreleasepool
	{
		char cwd[1024];
		if (!getcwd(cwd, sizeof(cwd))) return "";
		NSFileManager *fm = NSFileManager.defaultManager;
		// 2026-11-05 (game batch 133b): while Grand Theft Auto VI is played (MACPORT_GTA6: the folder its launcher page installed),
		// its own mods' placements alone; else GTA V's mods folder (the game runs in its data folder, paths.cpp)
		const char *gta6 = getenv("MACPORT_GTA6");
		NSArray<NSString *> *roots = @[gta6 && gta6[0] && strcmp(gta6, "0") ? [@(gta6) stringByAppendingPathComponent:@"mods"] : [@(cwd) stringByAppendingPathComponent:@"mods"]];
		for (NSString *mods in roots)
		for (NSString *name in [[fm contentsOfDirectoryAtPath:mods error:nil] sortedArrayUsingSelector:@selector(compare:)])
		{
			if ([name hasPrefix:@"_"] || [name hasPrefix:@"."]) continue;	// switched off
			NSString *dir = [mods stringByAppendingPathComponent:name];
			BOOL isDir = NO;
			if (![fm fileExistsAtPath:dir isDirectory:&isDir] || !isDir) continue;
			for (NSString *f in [[fm contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(compare:)])
				if ([f.pathExtension.lowercaseString isEqualToString:@"xml"] && ![f hasPrefix:@"."])
				{
					const int n = PlFile([dir stringByAppendingPathComponent:f], s_out);
					if (n) fprintf(stderr, "[macport] mods: %s/%s: %d placements\n", name.UTF8String, f.UTF8String, n);
				}
		}
	}
	return s_out.c_str();
}
