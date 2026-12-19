#pragma once
#include <endian.h>
// city.cpp's fallback names
#define __bswap32(x) __builtin_bswap32(x)
#define __bswap64(x) __builtin_bswap64(x)
