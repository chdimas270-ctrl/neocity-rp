// MSVC <direct.h>
#pragma once
#include <unistd.h>
#include <sys/stat.h>
static inline int _mkdir(const char *p) { return mkdir(p, 0755); }
#define _getcwd getcwd
#define _chdir  chdir
#define _rmdir  rmdir
