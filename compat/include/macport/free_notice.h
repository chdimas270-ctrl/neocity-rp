// The port's "free forever" notice, sealed (tools/make_free_notice.py): the words are in no binary in the clear. Everything here is
// inlined where it's used, so what opens it isn't one function to patch: libgtacompat's launcher and boot logo, and the game itself.
//
// mpfn_open(out, cap): the words in out. 1 when the three sealed copies are all intact and agree, 0 when not (out then has the words
// from the reserve copy, or "" if that's altered too).
#pragma once
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include "free_notice_data.h"

#define MPFN_INLINE static inline __attribute__((always_inline))

MPFN_INLINE uint32_t mpfn_rotr(uint32_t x, int n) { return (x >> n) | (x << (32 - n)); }
MPFN_INLINE uint32_t mpfn_rotl(uint32_t x, int n) { return (x << n) | (x >> (32 - n)); }

#define MPFN_G(a, b, c, d, x, y) \
	v[a] = v[a] + v[b] + (x); v[d] = mpfn_rotr(v[d] ^ v[a], 16); v[c] += v[d]; v[b] = mpfn_rotr(v[b] ^ v[c], 12); \
	v[a] = v[a] + v[b] + (y); v[d] = mpfn_rotr(v[d] ^ v[a], 8); v[c] += v[d]; v[b] = mpfn_rotr(v[b] ^ v[c], 7);

// BLAKE2s, 32 bytes, no key
MPFN_INLINE void mpfn_hash(const uint8_t *data, size_t len, uint8_t out[32])
{
	static const uint8_t s[10][16] = {
		{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 }, { 14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3 },
		{ 11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4 }, { 7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8 },
		{ 9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13 }, { 2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9 },
		{ 12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11 }, { 13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10 },
		{ 6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5 }, { 10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0 } };
	static const uint32_t iv[8] = { 0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A, 0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19 };
	uint32_t h[8];
	memcpy(h, iv, sizeof h);
	h[0] ^= 0x01010020;
	size_t off = 0;
	uint64_t t = 0;
	for (;;)
	{
		const size_t left = len - off, take = left <= 64 ? left : 64;
		const int last = left <= 64;
		uint32_t m[16], v[16];
		memset(m, 0, sizeof m);
		memcpy(m, data + off, take);
		off += take;
		t += take;
		memcpy(v, h, 32);
		memcpy(v + 8, iv, 32);
		v[12] ^= (uint32_t)t;
		v[13] ^= (uint32_t)(t >> 32);
		if (last) v[14] = ~v[14];
		for (int r = 0; r < 10; r++)
		{
			const uint8_t *q = s[r];
			MPFN_G(0, 4, 8, 12, m[q[0]], m[q[1]]) MPFN_G(1, 5, 9, 13, m[q[2]], m[q[3]]) MPFN_G(2, 6, 10, 14, m[q[4]], m[q[5]])
			MPFN_G(3, 7, 11, 15, m[q[6]], m[q[7]]) MPFN_G(0, 5, 10, 15, m[q[8]], m[q[9]]) MPFN_G(1, 6, 11, 12, m[q[10]], m[q[11]])
			MPFN_G(2, 7, 8, 13, m[q[12]], m[q[13]]) MPFN_G(3, 4, 9, 14, m[q[14]], m[q[15]])
		}
		for (int i = 0; i < 8; i++) h[i] ^= v[i] ^ v[i + 8];
		if (last) break;
	}
	memcpy(out, h, 32);
}
#undef MPFN_G

// ChaCha20 (RFC 8439), in place
MPFN_INLINE void mpfn_stream(const uint8_t key[32], const uint8_t nonce[12], uint8_t *buf, size_t len)
{
	uint32_t st[16] = { 0x61707865, 0x3320646e, 0x79622d32, 0x6b206574 };
	memcpy(st + 4, key, 32);
	st[12] = 1;
	memcpy(st + 13, nonce, 12);
	for (size_t off = 0; off < len; off += 64, st[12]++)
	{
		uint32_t x[16];
		memcpy(x, st, sizeof x);
		for (int r = 0; r < 10; r++)
		{
			static const uint8_t q[8][4] = { { 0, 4, 8, 12 }, { 1, 5, 9, 13 }, { 2, 6, 10, 14 }, { 3, 7, 11, 15 }, { 0, 5, 10, 15 }, { 1, 6, 11, 12 }, { 2, 7, 8, 13 }, { 3, 4, 9, 14 } };
			for (int i = 0; i < 8; i++)
			{
				const int a = q[i][0], b = q[i][1], c = q[i][2], d = q[i][3];
				x[a] += x[b]; x[d] = mpfn_rotl(x[d] ^ x[a], 16);
				x[c] += x[d]; x[b] = mpfn_rotl(x[b] ^ x[c], 12);
				x[a] += x[b]; x[d] = mpfn_rotl(x[d] ^ x[a], 8);
				x[c] += x[d]; x[b] = mpfn_rotl(x[b] ^ x[c], 7);
			}
		}
		for (int i = 0; i < 16; i++) x[i] += st[i];
		const uint8_t *ks = (const uint8_t *)x;
		for (size_t j = 0; j < 64 && off + j < len; j++) buf[off + j] ^= ks[j];
	}
}

// One sealed copy opened into buf (MPFN_LEN + 32 bytes): whether its tag is right
MPFN_INLINE int mpfn_one(const uint8_t *a, const uint8_t *b, const uint8_t *n, const uint8_t *c, int i, uint8_t *buf)
{
	uint8_t key[32], tag[32], diff = 0;
	for (int j = 0; j < 32; j++) key[j] = a[j] ^ b[j] ^ mpfn_s[(j + i) % 32];
	memcpy(buf, c, MPFN_LEN + 32);
	mpfn_stream(key, n, buf, MPFN_LEN + 32);
	mpfn_hash(buf, MPFN_LEN, tag);
	for (int j = 0; j < 32; j++) diff |= tag[j] ^ buf[MPFN_LEN + j];
	return diff == 0;
}

MPFN_INLINE int mpfn_open(char *out, size_t cap)
{
	uint8_t first[MPFN_LEN + 32], buf[MPFN_LEN + 32];
	int good = mpfn_one(mpfn_a0, mpfn_b0, mpfn_n0, mpfn_c0, 0, first);
	good += mpfn_one(mpfn_a1, mpfn_b1, mpfn_n1, mpfn_c1, 1, buf) && !memcmp(first, buf, MPFN_LEN);
	good += mpfn_one(mpfn_a2, mpfn_b2, mpfn_n2, mpfn_c2, 2, buf) && !memcmp(first, buf, MPFN_LEN);
	const int ok = good == 3;
	if (!ok && !mpfn_one(mpfn_a3, mpfn_b3, mpfn_n3, mpfn_c3, 3, first))
		memset(first, 0, sizeof first);
	size_t n = strnlen((const char *)first, MPFN_LEN);
	if (n >= cap) n = cap - 1;
	memcpy(out, first, n);
	out[n] = 0;
	return ok;
}
