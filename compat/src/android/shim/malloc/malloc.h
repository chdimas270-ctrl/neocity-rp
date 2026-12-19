#pragma once
#include <malloc.h>
#ifndef malloc_size
#define malloc_size(p) malloc_usable_size(p)
#endif
