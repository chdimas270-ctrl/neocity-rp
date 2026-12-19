#include "paths.h"
#include "utf.h"

#include <mach-o/dyld.h>
#include <limits.h>
#include <stdio.h>
#include <sys/stat.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <vector>

#if !MACPORT_IOS
#include <CoreFoundation/CoreFoundation.h>
#include "macwin.h"
extern "C" const char *compat_LogDir(void);	// exceptions.cpp: the Logs folder
#endif

namespace compat {

std::string MapPath(const char *p)
{
	std::string out;
	if (!p) return out;
	if (!strncmp(p, "\\\\?\\", 4) || !strncmp(p, "//?/", 4)) p += 4;
	if (((p[0] >= 'A' && p[0] <= 'Z') || (p[0] >= 'a' && p[0] <= 'z')) && p[1] == ':')
	{
		p += 2;
		if (*p != '\\' && *p != '/') out.push_back('/');	// "C:foo" -> "/foo"
	}
	out.reserve(strlen(p) + 1);
	for (; *p; ++p)
	{
		char c = *p == '\\' ? '/' : *p;
		if (c == '/' && !out.empty() && out.back() == '/') continue;
		out.push_back(c);
	}
	return out;
}

std::string MapPath(const wchar_t *p) { return p ? MapPath(to_utf8(p).c_str()) : std::string(); }

// Built on first use: CompatStartup (a constructor, exceptions.cpp) calls InitPaths before this file's static
// initializers run, and file-scope strings constructed then were emptied again, so the whole search ran twice
// (2026-10-25: the Mac app's folder picker could have asked twice).
struct PathStore { std::string dataDir, exePath; };
static PathStore &Paths() { static PathStore p; return p; }
static bool s_dataMissing = false;
bool DataMissing() { return s_dataMissing; }

const std::string &DataDir() { if (Paths().dataDir.empty()) InitPaths(); return Paths().dataDir; }
const std::string &ExecutablePath() { if (Paths().exePath.empty()) InitPaths(); return Paths().exePath; }

// A folder holds the game data if common.rpf is in it.
static bool HasGameData(const std::string &dir)
{
	struct stat st;
	return stat((dir + "/common.rpf").c_str(), &st) == 0 && S_ISREG(st.st_mode);
}

#if !MACPORT_IOS
// The Mac app for others (2026-10-25, tools/make_mac_app.sh). The data folder the player picked, remembered.
static std::string SavedDataFolder()
{
	std::string out;
	CFTypeRef v = CFPreferencesCopyAppValue(CFSTR("dataFolder"), kCFPreferencesCurrentApplication);
	char buf[PATH_MAX];
	if (v && CFGetTypeID(v) == CFStringGetTypeID() && CFStringGetFileSystemRepresentation((CFStringRef)v, buf, sizeof(buf))) out = buf;
	if (v) CFRelease(v);
	return out;
}
static void SaveDataFolder(const std::string &dir)
{
	CFStringRef v = CFStringCreateWithFileSystemRepresentation(NULL, dir.c_str());
	CFPreferencesSetAppValue(CFSTR("dataFolder"), v, kCFPreferencesCurrentApplication);
	CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication);
	CFRelease(v);
}
// The phone's data set (its BC textures converted to ETC2/EAC, tools/etc_convert.py; the one the players have):
// DXMT takes the converted blocks as they are only on its path for GPUs without BC, which a Mac's GPU isn't. Its
// update2.rpf is 277,832,704 bytes, decrypted or not; the build report of the set says "phone".
static bool PhoneData(const std::string &dir)
{
	struct stat st;
	if (stat((dir + "/update/update2.rpf").c_str(), &st) == 0 && st.st_size == 277832704) return true;
	if (FILE *f = fopen((dir + "/litebuild_report.json").c_str(), "rb"))
	{
		char head[256] = {};
		fread(head, 1, sizeof(head) - 1, f);
		fclose(f);
		return strstr(head, "\"profile\": \"phone\"") != NULL;
	}
	return false;
}
static void PatchProgress(int done, int total, const char *archive)
{
	fprintf(stderr, "[macport] preparing the game data: %d / %d %s\n", done + 1, total, archive);
}
#endif

// The data folder, first match: $GTA5_DATA_DIR; (iOS) GTAV in the app's Documents, where the Files app puts it; (Mac)
// the folder the player picked once, a GTAV folder beside GTA V.app, ~/Documents/GTAV; the app bundle's
// Contents/Resources/GTAData; the executable's folder; a "data" folder next to it (~/gtamac/bin and ~/gtamac/data);
// the working directory. None on a Mac: the player picks one (and it's remembered).
void InitPaths()
{
	if (!Paths().dataDir.empty()) return;
	std::vector<std::string> candidates;
	if (const char *env = getenv("GTA5_DATA_DIR")) if (*env) candidates.push_back(env);
#if MACPORT_IOS
	if (const char *home = getenv("HOME")) candidates.push_back(std::string(home) + "/Documents/GTAV");
#else
	const std::string saved = SavedDataFolder();
	if (!saved.empty()) candidates.push_back(saved);
#endif
	char exe[PATH_MAX], buf[PATH_MAX];
	uint32_t size = sizeof(exe);
	if (_NSGetExecutablePath(exe, &size) == 0 && realpath(exe, buf))
	{
		std::string exeDir = buf;
		size_t slash = exeDir.rfind('/');
		exeDir.resize(slash == std::string::npos ? 0 : slash);
		candidates.push_back(exeDir + "/../Resources/GTAData");
#if !MACPORT_IOS
		candidates.push_back(exeDir + "/../../../GTAV");	// beside GTA V.app (the executable in GTA V.app/Contents/MacOS)
		if (const char *home = getenv("HOME")) candidates.push_back(std::string(home) + "/Documents/GTAV");
#endif
		candidates.push_back(exeDir);
		candidates.push_back(exeDir + "/../data");
	}
	if (getcwd(buf, sizeof(buf))) candidates.push_back(buf);
	for (const std::string &c : candidates)
		if (realpath(c.c_str(), buf) && HasGameData(buf)) { Paths().dataDir = buf; break; }
	if (Paths().dataDir.empty())
	{
		fprintf(stderr, "GTA V: no game data (common.rpf) found. Looked in:\n");
		for (const std::string &c : candidates) fprintf(stderr, "  %s\n", c.c_str());
#if MACPORT_IOS
		// the app says so on screen (user32_window.cpp) instead of vanishing; the data goes in Documents/GTAV
		s_dataMissing = true;
		const char *home = getenv("HOME");
		Paths().dataDir = std::string(home ? home : "") + "/Documents/GTAV";
#else
		fprintf(stderr, "Set GTA5_DATA_DIR to the folder with the game's .rpf files.\n");
		const char *title = "Grand Theft Auto V can't find its game data";
		const char *text = "Choose the GTAV folder: the one with common.rpf, x64a.rpf and the update folder (the same "
		                   "folder as on the iPhone or iPad, or a PC install). It's remembered for next time.\n\n"
		                   "A folder named GTAV beside the app, or in Documents, is found without asking.";
		char picked[PATH_MAX];
		while (macwin_choose_folder(title, text, picked, sizeof(picked)))
		{
			if (realpath(picked, buf) && HasGameData(buf))
			{
				Paths().dataDir = buf;
				SaveDataFolder(Paths().dataDir);
				break;
			}
			title = "That folder isn't the game data";
			text = "It has no common.rpf. Choose the GTAV folder itself: the one with common.rpf, x64a.rpf and the update folder.";
		}
		if (Paths().dataDir.empty()) _exit(1);
#endif
	}
	while (Paths().dataDir.size() > 1 && Paths().dataDir.back() == '/') Paths().dataDir.pop_back();
	Paths().exePath = Paths().dataDir + "/GTA5.exe";
	chdir(Paths().dataDir.c_str());
#if !MACPORT_IOS
	fprintf(stderr, "[macport] game data: %s\n", Paths().dataDir.c_str());
	// the decryption patches (tools/rpfdecrypt) the phone's players have as GTAV_patch: beside the data folder or in
	// Documents, applied once as on the phone (user32_window.cpp PrepareAndStartGame)
	std::vector<std::string> patchDirs = { Paths().dataDir.substr(0, Paths().dataDir.rfind('/')) + "/GTAV_patch" };
	if (const char *home = getenv("HOME")) patchDirs.push_back(std::string(home) + "/Documents/GTAV_patch");
	for (const std::string &patchDir : patchDirs)
	{
		struct stat st;
		if (stat(patchDir.c_str(), &st) != 0 || !S_ISDIR(st.st_mode)) continue;
		fprintf(stderr, "[macport] applying %s\n", patchDir.c_str());
		if (!ApplyDataPatches(patchDir, Paths().dataDir, PatchProgress))
		{
			macwin_message_box(("The game data doesn't match its decryption patches (" + patchDir + "). Delete the "
			                    "GTAV_patch folder if the data was already patched, and see run.log in " + compat_LogDir() + ".").c_str(),
			                   "Grand Theft Auto V", 0, 2);
			_exit(1);
		}
		break;
	}
	if (!getenv("DXMT_FORCE_BC_DECODE") && PhoneData(Paths().dataDir))
	{
		setenv("DXMT_FORCE_BC_DECODE", "1", 0);
		fprintf(stderr, "[macport] the phone's data set (ETC2/EAC textures): DXMT's no-BC path (DXMT_FORCE_BC_DECODE=1)\n");
	}
#endif
}

} // namespace compat
