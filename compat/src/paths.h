// Windows path -> macOS path mapping for the compat runtime.
//
//   - '\' becomes '/', repeated separators collapse, "\\?\" prefixes go.
//   - A drive-letter path ("C:\...") loses its drive: shell folders the game asks for (Documents,
//     AppData) are already macOS paths, so drive letters only remain in hard-coded paths, which
//     then resolve from "/" and simply don't exist.
//   - Relative paths stay relative to the current directory, which starts as the game data
//     directory: $GTA5_DATA_DIR, else the directory holding the executable.
//
// APFS volumes are case-insensitive by default, matching Windows; nothing is case-folded here.
#pragma once
#include <string>
#include <vector>

namespace compat {

std::string MapPath(const char *winPathUtf8);
std::string MapPath(const wchar_t *winPath);

const std::string &DataDir();			// absolute, no trailing '/'
const std::string &ExecutablePath();	// what GetModuleFileName(NULL) reports: <DataDir>/GTA5.exe

void InitPaths();						// called once at startup (chdir to the data dir)
bool DataMissing();						// iOS: no common.rpf anywhere (DataDir() is where it should go)

// datapatch.cpp: applies tools/rpfdecrypt patches (<rel>.rpfpatch under patchDir) to dataDir; on success marks
// dataDir/.macport_decrypted and removes patchDir. progress(done, total, archive) runs before each archive.
bool ApplyDataPatches(const std::string &patchDir, const std::string &dataDir, void (*progress)(int, int, const char *));

// datapatch.cpp (2026-10-31): whether the October 18 fix is in dataDir's update/update2.rpf, i.e. the five scripts the
// data conversion left encrypted can be read now. 1 yes, 0 no (*broken: those scripts), -1 can't tell (no update2.rpf,
// an encrypted table of contents, none of the five in it).
int CheckOct18Fix(const std::string &dataDir, std::vector<std::string> *broken);

} // namespace compat
