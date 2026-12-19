#pragma once
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
enum { kCCHmacAlgSHA1 = 0, kCCHmacAlgSHA256 = 2 };
void CCHmac(int algorithm, const void *key, size_t keyLength, const void *data, size_t dataLength, void *macOut);
#ifdef __cplusplus
}
#endif
