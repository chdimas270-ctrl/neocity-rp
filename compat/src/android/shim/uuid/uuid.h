#pragma once
#include <stdio.h>
#include <stdlib.h>
static inline void uuid_generate_random(unsigned char *u) { arc4random_buf(u, 16); u[6] = (unsigned char)((u[6] & 0x0F) | 0x40); u[8] = (unsigned char)((u[8] & 0x3F) | 0x80); }
static inline void uuid_generate_time(unsigned char *u) { uuid_generate_random(u); }
static inline void uuid_unparse_lower(const unsigned char *u, char *out)
{
	snprintf(out, 37, "%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x", u[0], u[1], u[2], u[3], u[4], u[5], u[6], u[7], u[8], u[9], u[10], u[11], u[12], u[13], u[14], u[15]);
}
