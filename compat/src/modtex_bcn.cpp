// macport: DXMT's BC block decoders (patches/dxmt/files/dxmt_bcn.cpp), built into libgtacompat for the launcher's
// IMPORT MOD (launcher.mm, 2026-10-27): textures too large for the game's pages are decoded and halved. The namespace
// is renamed so this copy and DXMT's own (in its dylib) can't meet.
#define dxmt compat_etc
#include "dxmt_bcn.cpp"	// patches/dxmt/files: build.py and the launcher harness put it on the include path
#undef dxmt
