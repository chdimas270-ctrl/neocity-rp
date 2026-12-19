// MSVC <malloc.h> for macOS
#pragma once
#ifdef __ANDROID__
// bionic's own (this folder comes first on the include path, and bionic's <stdlib.h> includes <malloc.h>: nothing here may include <stdlib.h>)
#include_next <malloc.h>
#include <alloca.h>
#define malloc_size(p) malloc_usable_size(p)
#else
#include <stdlib.h>
#include <alloca.h>
#include <malloc/malloc.h>
#endif
#ifndef _alloca
#define _alloca(n) __builtin_alloca(n)
#endif
#define _msize(p) malloc_size(p)
